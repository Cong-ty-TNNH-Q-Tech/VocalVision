"""2-Stage Fine-Tuning & ONNX Export for YOLO26m-VN (86 classes: COCO 80 + 6 VN Street classes).

Usage:
  1. Prepare dataset with prepare_vn_dataset.py -> data/vn_street/data.yaml
  2. Train & export (recommended on GPU / Google Colab):
       python tool/vn_street_finetune/train_yolo26m_vn.py --data data/vn_street/data.yaml
  3. Smoke-test pipeline without GPU/real dataset:
       python tool/vn_street_finetune/train_yolo26m_vn.py --verify-pipeline
"""
from __future__ import annotations

import argparse
import re
import shutil
import tempfile
from pathlib import Path

import cv2
import numpy as np
import onnxruntime as ort
import torch
import yaml
from ultralytics import YOLO

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_YAML = Path(__file__).resolve().parent / "dataset_vn_street.yaml"
DART_VN_FILE = ROOT / "app" / "lib" / "engine" / "classes_vn_street.dart"
ONNX_OUT_PATH = ROOT / "app" / "assets" / "models" / "yolo26m_vn.onnx"


def check_dart_sync() -> dict[int, str]:
    cfg = yaml.safe_load(DEFAULT_YAML.read_text(encoding="utf-8"))
    yaml_names = {int(k): str(v) for k, v in cfg["names"].items()}
    assert len(yaml_names) == 86, f"Expected 86 classes in YAML, got {len(yaml_names)}"

    dart_text = DART_VN_FILE.read_text(encoding="utf-8")
    for cid in range(80, 86):
        name = yaml_names[cid]
        m = re.search(rf"cocoId:\s*{cid},\s*key:\s*'{re.escape(name)}'", dart_text)
        assert m is not None, f"Mismatch between YAML ({cid}: {name}) and {DART_VN_FILE}"
    return yaml_names


def export_verified_onnx(weights_path: Path, dst_onnx: Path, *, imgsz: int = 640) -> Path:
    model = YOLO(str(weights_path))
    exported = Path(
        model.export(
            format="onnx",
            imgsz=imgsz,
            opset=17,
            simplify=True,
            dynamic=False,
            half=False,
            nms=False,
        )
    ).resolve()
    sess = ort.InferenceSession(str(exported), providers=["CPUExecutionProvider"])
    out_shape = sess.get_outputs()[0].shape
    assert out_shape == [1, 300, 6], f"Expected End-to-End [1, 300, 6], got {out_shape}"

    dst_onnx.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(exported, dst_onnx)
    size_mb = dst_onnx.stat().st_size / (1024 * 1024)
    print(f"Đã xuất & kiểm chứng YOLO26m-VN -> {dst_onnx} ({size_mb:.2f} MB, output={out_shape})")
    return dst_onnx


def verify_pipeline_smoke() -> int:
    from prepare_vn_dataset import prepare_dataset

    yaml_names = check_dart_sync()
    print(f"1/3 Khớp đồng bộ 86 lớp giữa YAML và classes_vn_street.dart (80..85={[yaml_names[i] for i in range(80, 86)]}).")

    with tempfile.TemporaryDirectory(prefix="vn_street_smoke_") as tmp:
        tmp_path = Path(tmp)
        raw_src = tmp_path / "raw_src"
        (raw_src / "images").mkdir(parents=True, exist_ok=True)
        (raw_src / "labels").mkdir(parents=True, exist_ok=True)
        src_cfg = {
            "names": {
                0: "stairs",
                1: "pothole",
                2: "utility_pole",
                3: "traffic_cone",
                4: "barrier",
                5: "glass_door",
            }
        }
        (raw_src / "data.yaml").write_text(yaml.safe_dump(src_cfg), encoding="utf-8")

        for idx in range(6):
            img = np.full((160, 160, 3), 120 + idx * 10, dtype=np.uint8)
            cv2.imwrite(str(raw_src / "images" / f"sample_{idx}.jpg"), img)
            (raw_src / "labels" / f"sample_{idx}.txt").write_text(
                f"{idx} 0.500000 0.500000 0.300000 0.400000\n",
                encoding="utf-8",
            )

        out_ds = tmp_path / "vn_street"
        counts = prepare_dataset([raw_src], out_ds, pseudo_label_coco=False)
        for cid in range(80, 86):
            assert counts[cid] == 1, f"Expected count 1 for class {cid}, got {counts[cid]}"
        print("2/3 Kiểm thử prepare_vn_dataset.py (remapping 6 lớp VN + split train/val/test) thành công.")

        cfg = yaml.safe_load((out_ds / "data.yaml").read_text(encoding="utf-8"))
        assert cfg["nc"] == 86 and cfg["names"][80] == "stairs" and cfg["names"][85] == "glass_door"
        print("3/3 Pipeline chuẩn bị dữ liệu & cấu hình huấn luyện 86 lớp sẵn sàng 100%.")
    return 0


def train(
    data_yaml: Path,
    *,
    base_weights: str,
    warmup_epochs: int,
    epochs: int,
    batch: int,
    imgsz: int,
    device: str,
    project: Path,
) -> Path:
    check_dart_sync()
    print(f"Bắt đầu Fine-tune YOLO26m-VN trên device={device}, data={data_yaml}")

    # Giai đoạn 1: Khóa backbone 10 lớp đầu, làm nóng head 86 lớp
    stage1 = YOLO(base_weights)
    stage1_res = stage1.train(
        data=str(data_yaml),
        epochs=warmup_epochs,
        imgsz=imgsz,
        batch=batch,
        device=device,
        freeze=10,
        lr0=0.005,
        cos_lr=True,
        hsv_h=0.015,
        hsv_s=0.7,
        hsv_v=0.5,
        mosaic=1.0,
        mixup=0.1,
        erasing=0.2,
        project=str(project),
        name="vn_stage1_warmup",
        exist_ok=True,
    )
    stage1_best = Path(stage1_res.save_dir) / "weights" / "best.pt"
    if not stage1_best.is_file():
        stage1_best = Path(stage1_res.save_dir) / "weights" / "last.pt"

    # Giai đoạn 2: Mở khóa toàn bộ mạng, tinh chỉnh học sâu toàn diện
    stage2 = YOLO(str(stage1_best))
    stage2_res = stage2.train(
        data=str(data_yaml),
        epochs=epochs,
        imgsz=imgsz,
        batch=batch,
        device=device,
        freeze=0,
        lr0=0.002,
        cos_lr=True,
        hsv_h=0.015,
        hsv_s=0.7,
        hsv_v=0.5,
        mosaic=1.0,
        mixup=0.1,
        erasing=0.2,
        close_mosaic=10,
        project=str(project),
        name="vn_stage2_full",
        exist_ok=True,
    )
    best_pt = Path(stage2_res.save_dir) / "weights" / "best.pt"
    if not best_pt.is_file():
        best_pt = Path(stage2_res.save_dir) / "weights" / "last.pt"

    return export_verified_onnx(best_pt, ONNX_OUT_PATH, imgsz=imgsz)


def main() -> int:
    ap = argparse.ArgumentParser(description="Fine-tune YOLO26m thêm 6 vật cản đường phố Việt Nam (86 lớp)")
    ap.add_argument("--data", type=Path, default=DEFAULT_YAML, help="Đường dẫn tới data.yaml đã chuẩn bị")
    ap.add_argument("--weights", default="yolo26m.pt", help="Weights YOLO26m nền tảng")
    ap.add_argument("--warmup-epochs", type=int, default=10, help="Số epoch giai đoạn 1 (freeze=10)")
    ap.add_argument("--epochs", type=int, default=60, help="Số epoch giai đoạn 2 (unfreeze toàn bộ)")
    ap.add_argument("--batch", type=int, default=16, help="Kích thước batch (khuyến nghị 16-32 trên GPU)")
    ap.add_argument("--imgsz", type=int, default=640, help="Độ phân giải đầu vào (640)")
    ap.add_argument("--device", default="0" if torch.cuda.is_available() else "cpu", help="GPU ('0') hoặc 'cpu'")
    ap.add_argument("--project", type=Path, default=ROOT / "runs" / "vn_street", help="Thư mục lưu checkpoints")
    ap.add_argument("--export-only", type=Path, default=None, help="Chỉ export một file .pt đã train xong sang yolo26m_vn.onnx")
    ap.add_argument("--verify-pipeline", action="store_true", help="Kiểm thử đồng bộ schema & remapping trên dữ liệu mẫu")
    args = ap.parse_args()

    if args.verify_pipeline:
        return verify_pipeline_smoke()
    if args.export_only is not None:
        check_dart_sync()
        export_verified_onnx(args.export_only, ONNX_OUT_PATH, imgsz=args.imgsz)
        return 0

    train(
        args.data,
        base_weights=args.weights,
        warmup_epochs=args.warmup_epochs,
        epochs=args.epochs,
        batch=args.batch,
        imgsz=args.imgsz,
        device=args.device,
        project=args.project,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
