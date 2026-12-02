"""Prepare & merge labeled Vietnamese street obstacle datasets into 86-class YOLO format.

Features:
  - Remaps external YOLO / Roboflow datasets (`data.yaml` or `classes.txt`) into VocalVision's
    86-class schema (COCO 0..79 + 6 VN obstacle classes 80..85):
      80: stairs       (cầu thang / bậc thềm)
      81: pothole      (ổ gà / hố ga)
      82: utility_pole (cột điện)
      83: traffic_cone (cọc tiêu)
      84: barrier      (rào chắn công trình)
      85: glass_door   (cửa kính)
  - Optional COCO pseudo-labeling via pretrained `yolo26m.pt` so fine-tuning does NOT
    forget existing COCO objects (person, motorcycle, car, bus, dog, etc.).
  - Stratified 80/15/5 train/val/test split + class balance report.
"""
from __future__ import annotations

import argparse
import hashlib
import random
import shutil
from collections import Counter
from pathlib import Path

import yaml

TARGET_YAML = Path(__file__).resolve().parent / "dataset_vn_street.yaml"
IMAGE_EXTS = {".jpg", ".jpeg", ".png", ".bmp", ".webp"}

SYNONYMS: dict[str, int] = {
    # 80: stairs
    "stair": 80,
    "stairs": 80,
    "staircase": 80,
    "stairway": 80,
    "steps": 80,
    "cau_thang": 80,
    "bac_them": 80,
    # 81: pothole
    "pothole": 81,
    "potholes": 81,
    "manhole": 81,
    "hole": 81,
    "o_ga": 81,
    "ho_ga": 81,
    # 82: utility_pole
    "utility_pole": 82,
    "utility pole": 82,
    "electric_pole": 82,
    "electric pole": 82,
    "power_pole": 82,
    "lamp_post": 82,
    "light_pole": 82,
    "pole": 82,
    "cot_dien": 82,
    # 83: traffic_cone
    "traffic_cone": 83,
    "traffic cone": 83,
    "cone": 83,
    "cones": 83,
    "pylon": 83,
    "coc_tieu": 83,
    # 84: barrier
    "barrier": 84,
    "barriers": 84,
    "barricade": 84,
    "construction_barrier": 84,
    "construction barrier": 84,
    "roadblock": 84,
    "fence": 84,
    "rao_chan": 84,
    # 85: glass_door
    "glass_door": 85,
    "glass door": 85,
    "glass_wall": 85,
    "glass wall": 85,
    "glass": 85,
    "sliding_glass_door": 85,
    "cua_kinh": 85,
}


def load_target_names() -> dict[int, str]:
    cfg = yaml.safe_load(TARGET_YAML.read_text(encoding="utf-8"))
    return {int(k): str(v) for k, v in cfg["names"].items()}


def normalize_name(name: str) -> str:
    return name.strip().lower().replace("-", "_").replace("  ", " ")


def build_name_to_target(target_names: dict[int, str]) -> dict[str, int]:
    mapping: dict[str, int] = {}
    for cid, name in target_names.items():
        mapping[normalize_name(name)] = cid
        mapping[normalize_name(name).replace(" ", "_")] = cid
        mapping[normalize_name(name).replace("_", " ")] = cid
    for alias, cid in SYNONYMS.items():
        mapping[normalize_name(alias)] = cid
        mapping[normalize_name(alias).replace("_", " ")] = cid
    return mapping


def read_source_names(src_dir: Path) -> dict[int, str]:
    for cand in (src_dir / "data.yaml", src_dir / "dataset.yaml"):
        if cand.is_file():
            cfg = yaml.safe_load(cand.read_text(encoding="utf-8"))
            names = cfg.get("names")
            if isinstance(names, dict):
                return {int(k): str(v) for k, v in names.items()}
            if isinstance(names, list):
                return {i: str(v) for i, v in enumerate(names)}
    classes_txt = src_dir / "classes.txt"
    if classes_txt.is_file():
        lines = [ln.strip() for ln in classes_txt.read_text(encoding="utf-8").splitlines() if ln.strip()]
        return {i: v for i, v in enumerate(lines)}
    raise FileNotFoundError(f"Không tìm thấy data.yaml hoặc classes.txt trong {src_dir}")


def find_image_label_pairs(src_dir: Path) -> list[tuple[Path, Path]]:
    pairs: list[tuple[Path, Path]] = []
    for img_path in sorted(src_dir.rglob("*")):
        if not img_path.is_file() or img_path.suffix.lower() not in IMAGE_EXTS:
            continue
        # Tìm file label tương ứng (images/foo.jpg -> labels/foo.txt hoặc cùng thư mục)
        lbl_cand1 = img_path.with_suffix(".txt")
        parts = list(img_path.parts)
        lbl_cand2: Path | None = None
        if "images" in parts:
            idx = len(parts) - 1 - parts[::-1].index("images")
            lbl_parts = parts.copy()
            lbl_parts[idx] = "labels"
            lbl_cand2 = Path(*lbl_parts).with_suffix(".txt")
        if lbl_cand2 is not None and lbl_cand2.is_file():
            pairs.append((img_path, lbl_cand2))
        elif lbl_cand1.is_file():
            pairs.append((img_path, lbl_cand1))
    return pairs


def iou_xywh(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ax1, ay1, ax2, ay2 = a[0] - a[2] / 2, a[1] - a[3] / 2, a[0] + a[2] / 2, a[1] + a[3] / 2
    bx1, by1, bx2, by2 = b[0] - b[2] / 2, b[1] - b[3] / 2, b[0] + b[2] / 2, b[1] + b[3] / 2
    ix1, iy1 = max(ax1, bx1), max(ay1, by1)
    ix2, iy2 = min(ax2, bx2), min(ay2, by2)
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    if inter <= 0.0:
        return 0.0
    union = a[2] * a[3] + b[2] * b[3] - inter
    return inter / union if union > 0.0 else 0.0


def create_sample_structure(root: Path) -> None:
    target_names = load_target_names()
    for split in ("train", "val", "test"):
        (root / "images" / split).mkdir(parents=True, exist_ok=True)
        (root / "labels" / split).mkdir(parents=True, exist_ok=True)
    yaml_copy = root / "data.yaml"
    cfg = {
        "path": str(root.resolve()),
        "train": "images/train",
        "val": "images/val",
        "test": "images/test",
        "nc": 86,
        "names": target_names,
    }
    yaml_copy.write_text(yaml.safe_dump(cfg, sort_keys=False, allow_unicode=True), encoding="utf-8")
    print(f"Đã tạo cấu trúc thư mục mẫu tại: {root}")


def prepare_dataset(
    sources: list[Path],
    out_dir: Path,
    *,
    pseudo_label_coco: bool = True,
    coco_weights: str = "yolo26m.pt",
    pseudo_conf: float = 0.45,
    seed: int = 42,
) -> Counter[int]:
    target_names = load_target_names()
    name_map = build_name_to_target(target_names)
    create_sample_structure(out_dir)

    yolo_teacher = None
    if pseudo_label_coco:
        from ultralytics import YOLO

        yolo_teacher = YOLO(coco_weights)

    records: list[tuple[Path, list[tuple[int, float, float, float, float]]]] = []
    skipped_classes: Counter[str] = Counter()

    for src in sources:
        src_names = read_source_names(src)
        pairs = find_image_label_pairs(src)
        print(f"Nguồn {src}: {len(pairs)} ảnh có nhãn, {len(src_names)} lớp.")
        for img_path, lbl_path in pairs:
            gt_boxes: list[tuple[int, float, float, float, float]] = []
            for raw_ln in lbl_path.read_text(encoding="utf-8").splitlines():
                parts = raw_ln.strip().split()
                if len(parts) < 5:
                    continue
                src_cid = int(float(parts[0]))
                raw_name = src_names.get(src_cid, str(src_cid))
                norm = normalize_name(raw_name)
                dst_cid = name_map.get(norm)
                if dst_cid is None:
                    skipped_classes[raw_name] += 1
                    continue
                xc, yc, w, h = [max(0.0, min(1.0, float(v))) for v in parts[1:5]]
                if w <= 0.002 or h <= 0.002:
                    continue
                gt_boxes.append((dst_cid, xc, yc, w, h))

            if yolo_teacher is not None:
                res = yolo_teacher.predict(str(img_path), conf=pseudo_conf, verbose=False)[0]
                if res.boxes is not None and len(res.boxes) > 0:
                    for b in res.boxes:
                        cid = int(b.cls.item())
                        if not (0 <= cid < 80):
                            continue
                        xc, yc, bw, bh = [float(v) for v in b.xywhn[0].tolist()]
                        if any(iou_xywh((xc, yc, bw, bh), (g[1], g[2], g[3], g[4])) > 0.50 for g in gt_boxes):
                            continue
                        gt_boxes.append((cid, xc, yc, bw, bh))

            if gt_boxes:
                records.append((img_path, gt_boxes))

    rng = random.Random(seed)
    rng.shuffle(records)
    n = len(records)
    n_train = max(1, int(n * 0.80)) if n >= 3 else n
    n_val = max(1, int(n * 0.15)) if n >= 3 else 0

    counts: Counter[int] = Counter()
    for i, (img_path, boxes) in enumerate(records):
        split = "train" if i < n_train else ("val" if i < n_train + n_val else "test")
        digest = hashlib.md5(str(img_path.resolve()).encode("utf-8")).hexdigest()[:8]
        stem = f"{img_path.stem}_{digest}"
        dst_img = out_dir / "images" / split / f"{stem}{img_path.suffix.lower()}"
        dst_lbl = out_dir / "labels" / split / f"{stem}.txt"
        shutil.copyfile(img_path, dst_img)
        dst_lbl.write_text(
            "\n".join(f"{c} {x:.6f} {y:.6f} {w:.6f} {h:.6f}" for c, x, y, w, h in boxes) + "\n",
            encoding="utf-8",
        )
        for c, *_ in boxes:
            counts[c] += 1

    print(f"\nTổng hợp xong {len(records)} ảnh -> {out_dir} (train={n_train}, val={n_val}, test={max(0, n - n_train - n_val)}).")
    print("Thống kê 6 lớp vật cản Việt Nam:")
    for cid in range(80, 86):
        cnt = counts[cid]
        warn = "  [CẢNH BÁO: < 200 mẫu]" if cnt < 200 else ""
        print(f"  {cid} ({target_names[cid]:<13}): {cnt:5d} box{warn}")
    if skipped_classes:
        print("Các lớp bị bỏ qua do chưa có trong 86 lớp:", dict(skipped_classes))
    return counts


def main() -> int:
    ap = argparse.ArgumentParser(description="Chuẩn bị dataset 86 lớp đường phố Việt Nam cho YOLO26m-VN")
    ap.add_argument("--sources", nargs="*", type=Path, default=[], help="Các thư mục dataset YOLO gốc")
    ap.add_argument("--out", type=Path, default=Path("data/vn_street"), help="Thư mục xuất chuẩn 86 lớp")
    ap.add_argument("--no-pseudo-label", action="store_true", help="Tắt tự động gắn nhãn COCO 80 bằng yolo26m.pt")
    ap.add_argument("--coco-weights", default="yolo26m.pt", help="Weights YOLO26m dùng làm teacher pseudo-label")
    ap.add_argument("--create-sample-structure", action="store_true", help="Chỉ tạo cây thư mục mẫu rỗng")
    args = ap.parse_args()

    if args.create_sample_structure:
        create_sample_structure(args.out)
        return 0
    if not args.sources:
        ap.error("Cần truyền ít nhất 1 thư mục nguồn qua --sources hoặc dùng --create-sample-structure")

    prepare_dataset(
        args.sources,
        args.out,
        pseudo_label_coco=not args.no_pseudo_label,
        coco_weights=args.coco_weights,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
