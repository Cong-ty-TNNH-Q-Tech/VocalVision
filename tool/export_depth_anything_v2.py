"""Export and verify Depth Anything V2 Small ONNX model for VocalVision.

Target output:
  app/assets/models/depth_anything_v2_small.onnx

Strategy:
  1. Download & benchmark `onnx-community/depth-anything-v2-small` quantized variants
     (`onnx/model_int8.onnx`, `onnx/model_quantized.onnx`) at fixed 252x252 input
     (18x18 ViT-S/14 patches, ImageNet mean=[0.485,0.456,0.406], std=[0.229,0.224,0.225]).
  2. If quantized HF ONNX fails at 252x252, exceeds 350 ms on CPU, or fails ops checks,
     fall back to exporting `depth-anything/Depth-Anything-V2-Small-hf` at fixed [1,3,252,252]
     (opset 17) and applying dynamic INT8 quantization on MatMul/Gemm (keeping Conv FP32).
  3. Verify input/output shapes, latency, and foreground > background disparity on bus.jpg/zidane.jpg.
"""
from __future__ import annotations

import shutil
import tempfile
import time
from pathlib import Path

import cv2
import numpy as np
import onnx
import onnxruntime as ort
from huggingface_hub import hf_hub_download

ROOT = Path(__file__).resolve().parents[1]
OUT_DIR = ROOT / "app" / "assets" / "models"
SAMPLES_DIR = ROOT / "app" / "assets" / "samples"
OUT_PATH = OUT_DIR / "depth_anything_v2_small.onnx"

IMG_SZ = 252  # 14 * 18 (valid patch multiple for DINOv2 ViT-S/14)
IMAGENET_MEAN = np.array([0.485, 0.456, 0.406], dtype=np.float32)
IMAGENET_STD = np.array([0.229, 0.224, 0.225], dtype=np.float32)


def preprocess_bgr(img: np.ndarray, size: int = IMG_SZ) -> np.ndarray:
    resized = cv2.resize(img, (size, size), interpolation=cv2.INTER_LINEAR)
    rgb = resized[:, :, ::-1].astype(np.float32) / 255.0
    norm = (rgb - IMAGENET_MEAN) / IMAGENET_STD
    return np.transpose(norm, (2, 0, 1))[None].astype(np.float32)


def benchmark_candidate(onnx_path: Path, tag: str) -> tuple[bool, float, dict]:
    try:
        m = onnx.load(str(onnx_path), load_external_data=False)
        opsets = [o.version for o in m.opset_import]
        opts = ort.SessionOptions()
        opts.intra_op_num_threads = 4
        opts.inter_op_num_threads = 1
        sess = ort.InferenceSession(str(onnx_path), sess_options=opts, providers=["CPUExecutionProvider"])
        inp = sess.get_inputs()[0]
        out_info = sess.get_outputs()[0]
    except Exception as e:
        print(f"[{tag}] Load failed: {e}")
        return False, 1e9, {"error": str(e)}

    latencies = []
    sample_stats = {}
    for sample in ("bus.jpg", "zidane.jpg"):
        img = cv2.imread(str(SAMPLES_DIR / sample))
        if img is None:
            return False, 1e9, {"error": f"Missing sample {sample}"}
        tensor = preprocess_bgr(img, IMG_SZ)
        try:
            # Warmup
            _ = sess.run(None, {inp.name: tensor})[0]
            t0 = time.perf_counter()
            runs = 3
            for _ in range(runs):
                raw_out = sess.run(None, {inp.name: tensor})[0]
            ms = (time.perf_counter() - t0) * 1000.0 / runs
            latencies.append(ms)
        except Exception as e:
            print(f"[{tag}] Inference failed on {sample}: {e}")
            return False, 1e9, {"error": str(e)}

        depth = np.squeeze(raw_out).astype(np.float32)
        if depth.shape != (IMG_SZ, IMG_SZ):
            print(f"[{tag}] Unexpected depth shape {depth.shape} on {sample}")
            return False, 1e9, {"error": f"bad shape {depth.shape}"}
        if not np.all(np.isfinite(depth)):
            print(f"[{tag}] Non-finite output on {sample}")
            return False, 1e9, {"error": "non-finite"}

        # Sanity check: center/lower subject foreground disparity vs top sky/background band
        top_bg = float(np.median(depth[: int(IMG_SZ * 0.16), :]))
        fg_center = float(np.percentile(depth[int(IMG_SZ * 0.35) : int(IMG_SZ * 0.85), int(IMG_SZ * 0.25) : int(IMG_SZ * 0.75)], 80))
        sample_stats[sample] = {
            "ms": round(ms, 1),
            "raw_shape": list(raw_out.shape),
            "min": round(float(depth.min()), 3),
            "max": round(float(depth.max()), 3),
            "top_bg": round(top_bg, 3),
            "fg_p80": round(fg_center, 3),
        }
        if fg_center <= top_bg:
            print(f"[{tag}] Warning: fg_p80 ({fg_center:.3f}) <= top_bg ({top_bg:.3f}) on {sample}")

    avg_ms = sum(latencies) / len(latencies)
    size_mb = onnx_path.stat().st_size / (1024 * 1024)
    print(f"[{tag}] OK: {size_mb:.2f} MB | avg_cpu={avg_ms:.1f} ms | opsets={opsets} | inp=({inp.name}, {inp.shape}) -> out=({out_info.name}, {out_info.shape})")
    for k, v in sample_stats.items():
        print(f"    {k}: {v}")
    ok_fg = all(v["fg_p80"] > v["top_bg"] for v in sample_stats.values())
    return ok_fg, avg_ms, {"size_mb": size_mb, "opsets": opsets, "samples": sample_stats}


def export_fallback_hf(tmp_dir: Path) -> Path:
    import torch
    from onnxruntime.quantization import QuantType, quantize_dynamic
    from transformers import AutoModelForDepthEstimation

    print("[fallback] Exporting depth-anything/Depth-Anything-V2-Small-hf at fixed 1x3x252x252...")
    model = AutoModelForDepthEstimation.from_pretrained("depth-anything/Depth-Anything-V2-Small-hf")
    model.eval()

    class DepthWrapper(torch.nn.Module):
        def __init__(self, inner: torch.nn.Module) -> None:
            super().__init__()
            self.inner = inner

        def forward(self, pixel_values: torch.Tensor) -> torch.Tensor:
            return self.inner(pixel_values=pixel_values).predicted_depth

    wrapper = DepthWrapper(model)
    dummy = torch.randn(1, 3, IMG_SZ, IMG_SZ, dtype=torch.float32)
    fp32_path = tmp_dir / "depth_v2_s_252_fp32.onnx"
    qint8_path = tmp_dir / "depth_v2_s_252_matmul_qint8.onnx"

    with torch.no_grad():
        torch.onnx.export(
            wrapper,
            dummy,
            str(fp32_path),
            input_names=["pixel_values"],
            output_names=["predicted_depth"],
            opset_version=17,
            do_constant_folding=True,
            dynamo=False,
        )

    quantize_dynamic(
        model_input=str(fp32_path),
        model_output=str(qint8_path),
        op_types_to_quantize=["MatMul", "Gemm"],
        weight_type=QuantType.QInt8,
    )
    return qint8_path


def main() -> int:
    tmp_dir = Path(tempfile.gettempdir()) / "vocalvision_depth_export"
    tmp_dir.mkdir(parents=True, exist_ok=True)
    print(f"Using temp dir: {tmp_dir}")

    candidates: list[tuple[str, Path, float]] = []

    for fname in ("onnx/model_int8.onnx", "onnx/model_quantized.onnx"):
        tag = Path(fname).name
        try:
            dl = Path(
                hf_hub_download(
                    repo_id="onnx-community/depth-anything-v2-small",
                    filename=fname,
                    local_dir=str(tmp_dir / "hf_onnx"),
                )
            )
            ok, ms, info = benchmark_candidate(dl, tag)
            if ok:
                candidates.append((tag, dl, ms))
        except Exception as e:
            print(f"[{tag}] Download/test failed: {e}")

    # Prefer fallback export if HF community quantized is missing, broken, or slow (>350ms on PC)
    need_fallback = not candidates or min(c[2] for c in candidates) > 350.0
    if need_fallback:
        try:
            fb_path = export_fallback_hf(tmp_dir)
            ok, ms, info = benchmark_candidate(fb_path, "fallback_matmul_qint8")
            if ok:
                candidates.append(("fallback_matmul_qint8", fb_path, ms))
        except Exception as e:
            print(f"[fallback] Export failed: {e}")

    if not candidates:
        print("ERROR: No verified Depth Anything V2 Small ONNX model produced.")
        return 1

    candidates.sort(key=lambda item: item[2])
    best_tag, best_path, best_ms = candidates[0]
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(best_path, OUT_PATH)
    size_mb = OUT_PATH.stat().st_size / (1024 * 1024)
    print(f"\n=== SELECTED {best_tag} -> {OUT_PATH} ({size_mb:.2f} MB, {best_ms:.1f} ms avg CPU) ===")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
