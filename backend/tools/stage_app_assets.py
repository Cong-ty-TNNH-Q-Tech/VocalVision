"""Sao chép mô hình thật vào `app/assets/` để Flutter chạy mà không cần backend.

Chạy:  python tools/stage_app_assets.py
Vào:   app/assets/models/yolov8n.onnx
       app/assets/tts/vi_VN-vais1000-medium.onnx (đã nhúng metadata cho sherpa)
       app/assets/tts/vi_VN-vais1000-medium.onnx.json
       app/assets/tts/vi_VN-vais1000-medium.tokens.txt (bảng phoneme cho sherpa)
       app/assets/tts/espeak-ng-data/  (bản cắt còn phần tiếng Việt)

Vì sao cắt espeak-ng-data: thư mục gốc 18 MB với 373 file, trong đó đa số là
từ điển của các ngôn ngữ khác. Tiếng Việt chỉ cần phon* + intonations + vi_dict
+ lang/aav/vi*  -> còn ~0.8 MB. App chỉ nói tiếng Việt/Anh nên phần thừa vô dụng.

File lớn không đưa lên git (xem .gitignore); ai clone repo cũng chạy script này
một lần là build được app.
"""
from __future__ import annotations

import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BACKEND = ROOT / "backend"
APP = ROOT / "app"
TTS_CACHE = ROOT / "tts"

VOICE = "vi_VN-vais1000-medium"

# đổi khi cách vá metadata thay đổi để stamp cũ tự vô hiệu (chạy lại script là
# model được vá lại từ gốc, khỏi phải nhớ xoá tay)
PATCH_SCHEMA = 2

# những thành phần espeak-ng cần cho tiếng Việt (tên khớp thực tế trên đĩa)
ESSENTIAL_FILES = [
    "phontab",
    "phonindex",
    "phondata",
    "phondata-manifest",
    "intonations",
    "vi_dict",
]
ESSENTIAL_LANG = ["aav/vi", "aav/vi-VN-x-central", "aav/vi-VN-x-south"]


def find_espeak_data() -> Path:
    for cand in (
        TTS_CACHE / ".venv" / "Lib" / "site-packages" / "piper" / "espeak-ng-data",
        TTS_CACHE / ".venv" / "lib" / "site-packages" / "piper" / "espeak-ng-data",
    ):
        if cand.is_dir():
            return cand
    raise SystemExit(
        "không thấy espeak-ng-data trong tts/.venv - chạy pip install piper-tts trước"
    )


def stage_yolo() -> None:
    src = BACKEND / "models" / "yolov8n.onnx"
    if not src.exists():
        raise SystemExit(f"thiếu {src} - chạy python tools/export_onnx.py trước")
    dst = APP / "assets" / "models" / src.name
    dst.parent.mkdir(parents=True, exist_ok=True)
    if not _fresh(src, dst):
        return
    shutil.copyfile(src, dst)
    print(f"yolo   : {size_mb(dst):6.1f} MB -> {rel(dst)}")


def _fresh(src: Path, dst: Path) -> bool:
    return not dst.exists() or dst.stat().st_mtime < src.stat().st_mtime


def size_mb(p: Path) -> float:
    return p.stat().st_size / 1e6


def rel(p: Path) -> str:
    return str(p.relative_to(ROOT))


def stage_voice() -> None:
    src_dir = TTS_CACHE / "model" / "piper"
    onnx = src_dir / f"{VOICE}.onnx"
    conf = src_dir / f"{VOICE}.onnx.json"
    if not onnx.exists() or not conf.exists():
        raise SystemExit(f"thiếu giọng {VOICE} trong {src_dir}")
    dst = APP / "assets" / "tts"
    dst.mkdir(parents=True, exist_ok=True)

    target = dst / onnx.name
    stamp = dst / f"{VOICE}.sherpa-meta.json"
    # copyfile không giữ mtime nên so mtime suông là không đủ: ghi thêm dấu
    # riêng của lần vá để chạy lại script nhiều lần không phá model đã vá
    src_fp = f"{onnx.stat().st_size}:{int(onnx.stat().st_mtime)}:schema{PATCH_SCHEMA}"
    done = stamp.exists() and stamp.read_text(encoding="utf-8") == src_fp
    if not done or not target.exists():
        patch_piper_metadata(onnx, conf, target)
        stamp.write_text(src_fp, encoding="utf-8")
    print(f"voice  : {size_mb(target):6.1f} MB -> {rel(target)} "
          f"(metadata sherpa: {'giữ nguyên' if done else 'vừa vá'})")

    conf_target = dst / conf.name
    if _fresh(conf, conf_target):
        shutil.copyfile(conf, conf_target)
    print(f"tokens : {size_mb(conf_target):6.1f} MB -> {rel(conf_target)}")

    tok = dst / f"{VOICE}.tokens.txt"
    tok.write_text(_sherpa_tokens_txt(conf), encoding="utf-8", newline="\n")
    print(f"tokens : {tok.stat().st_size} byte -> {rel(tok)}")


def _sherpa_tokens_txt(conf: Path) -> str:
    """Đổi `phoneme_id_map` trong .onnx.json thành tokens.txt mà sherpa đọc được.

    Vì sao phải đổi: bản piper 1.0 chỉ có bảng ánh xạ trong JSON, còn
    piper-phonemize-lexicon.cc:ReadTokens của sherpa mong mỗi dòng là
    "<ký_hiệu> <id>" (ký tự đơn codepoint). Riêng dấu cách thì dòng chỉ ghi
    số id - đó là cách ReadTokens nhận ra symbol ' '.
    """
    import json

    cfg = json.loads(conf.read_text(encoding="utf-8"))
    table = cfg["phoneme_id_map"]
    lines = []
    for sym in sorted(table, key=lambda s: table[s][0]):
        ids = table[sym]
        if len(ids) != 1:
            raise SystemExit(f"ký hiệu {sym!r} có nhiều id {ids} - không map được")
        if len(sym) != 1:
            raise SystemExit(f"ký hiệu {sym!r} dài {len(sym)} codepoint")
        if sym == " ":
            lines.append(str(ids[0]))  # dòng trắng tinh = dấu cách
        else:
            lines.append(f"{sym} {ids[0]}")
    return "\n".join(lines) + "\n"


def patch_piper_metadata(src: Path, conf: Path, dst: Path) -> None:
    """Nhúng metadata vào ONNX để sherpa-onnx nhận ra đây là model Piper.
    Vì sao phải vá: giọng VAIS export từ piper 1.0 chỉ để cấu hình trong file
    .onnx.json, còn sherpa-onnx (csrc/offline-tts-vits-model.cc:Init) đọc
    `sample_rate`, `n_speakers`, `language`, `comment`, `frontend` trực tiếp từ
    custom_metadata của đồ thị ONNX; thiếu là dừng ngay lúc khởi tạo:
    "'sample_rate' does not exist in the metadata". piper 1.2+ tự ghi sẵn các
    key này, model cũ thì không - nên mình ghi hộ một lần lúc staging.
    """
    import json

    import onnx

    cfg = json.loads(conf.read_text(encoding="utf-8"))
    audio = cfg.get("audio", {})
    lang = cfg.get("language", {})
    meta = {
        "sample_rate": str(audio.get("sample_rate", 22050)),
        "n_speakers": str(cfg.get("num_speakers", 1)),
        "add_blank": "0",
        "language": lang.get("code", "vi_VN"),
        # sherpa đưa nguyên giá trị key này cho espeak_SetVoiceByName
        # (offline-tts-vits-impl.h:260 -> ConvertTextToTokenIds(text,
        # meta_data.voice)), nên đây phải là TÊN VOICE espeak-ng chứ không phải
        # tên model. Để sai thành "vi_VN-vais1000-medium" thì mọi câu trả về
        # rỗng: "Failed to set eSpeak-ng voice". Piper sinh ra từ voice `vi`
        # (lang/aav/vi, dòng `language vi`) -> ghi đúng mã đó, không cần đoán
        # espeak có accept dạng "vi_VN" hay không.
        "voice": lang.get("code", "vi_VN").split("_")[0].lower(),
        "frontend": "espeak-ng",
        # sherpa bật nhánh Piper khi comment chứa chữ "piper"
        "comment": f"piper-{cfg.get('piper_version', '1.0.0')} staged-for-sherpa",
    }
    model = onnx.load(str(src))
    del model.metadata_props[:]
    for k, v in meta.items():
        entry = model.metadata_props.add()
        entry.key, entry.value = k, v
    onnx.save(model, str(dst))



def stage_espeak() -> None:
    src = find_espeak_data()
    dst = APP / "assets" / "tts" / "espeak-ng-data"
    dst.mkdir(parents=True, exist_ok=True)
    copied = missing = 0
    bytes_out = 0
    for name in ESSENTIAL_FILES:
        f = src / name
        if not f.exists():
            missing += 1
            print(f"  bo qua (khong co tren dia): {name}")
            continue
        target = dst / name
        if _fresh(f, target):
            shutil.copyfile(f, target)
        copied += 1
        bytes_out += target.stat().st_size
    for name in ESSENTIAL_LANG:
        f = src / "lang" / Path(*name.split("/"))
        if not f.exists():
            missing += 1
            continue
        target = dst / "lang" / Path(*name.split("/"))
        target.parent.mkdir(parents=True, exist_ok=True)
        if _fresh(f, target):
            shutil.copyfile(f, target)
        copied += 1
        bytes_out += target.stat().st_size
    print(f"espeak : {copied} file, {bytes_out / 1e6:.1f} MB (bản gốc 18.2 MB), "
          f"thiếu {missing}")
    if copied == 0:
        raise SystemExit("không sao chép được file espeak nào")


def stage_samples() -> None:
    """Ảnh mẫu cho chế độ phát lại trên Windows desktop (không có camera).

    Lấy trực tiếp từ gói ultralytics để khỏi tải từ mạng: bus.jpg có người + xe
    buýt, zidane.jpg có hai người rất gần - đủ để nghiệm cả ba mức cảnh báo.
    """
    import ultralytics

    src_dir = Path(ultralytics.__file__).parent / "assets"
    dst = APP / "assets" / "samples"
    dst.mkdir(parents=True, exist_ok=True)
    got = 0
    for name in ("bus.jpg", "zidane.jpg"):
        f = src_dir / name
        if not f.exists():
            print(f"  bo qua (khong co): {name}")
            continue
        target = dst / name
        if _fresh(f, target):
            shutil.copyfile(f, target)
        got += 1
    print(f"samples: {got} anh mau -> {rel(dst)}")


def write_stamp() -> None:
    """Ghi dấu vết để app báo lỗi dễ thương khi thiếu asset."""
    stamp = APP / "assets" / "tts" / "MANIFEST.txt"
    stamp.write_text(
        "Piper voice : vi_VN-vais1000-medium (medium, 22050 Hz, 1 speaker)\n"
        "Nguồn       : HuggingFace rhasspy/piper-voices\n"
        "espeak-ng   : bản cắt riêng cho tiếng Việt (xem backend/tools/stage_app_assets.py)\n"
        "Tái tạo     : python backend/tools/stage_app_assets.py\n",
        encoding="utf-8")


def main() -> int:
    if not APP.is_dir():
        raise SystemExit(f"không có thư mục app tại {APP}")
    stage_yolo()
    stage_voice()
    stage_espeak()
    stage_samples()
    write_stamp()
    total = sum(f.stat().st_size for f in (APP / "assets").rglob("*") if f.is_file())
    print(f" total: {total / 1e6:.1f} MB in app/assets")
    return 0


if __name__ == "__main__":
    sys.exit(main())
