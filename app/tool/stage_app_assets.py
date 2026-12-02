"""Sinh lại `app/assets/` từ các model gốc - công cụ dev, không phải một phần của app.

```
python app/tool/stage_app_assets.py
```

Đầu ra (đã commit trong repo, nên người dùng chỉ cần clone + `flutter run`):
  app/assets/models/yolov8n.onnx
  app/assets/tts/vi_VN-vais1000-medium.onnx        (đã nhúng metadata cho sherpa)
  app/assets/tts/vi_VN-vais1000-medium.onnx.json
  app/assets/tts/vi_VN-vais1000-medium.tokens.txt   (bảng phoneme cho sherpa)
  app/assets/tts/espeak-ng-data/                   (bản cắt riêng cho tiếng Việt)
  app/assets/samples/{bus,zidane}.jpg              (ảnh mẫu cho desktop)

Vì sao script vẫn sống sau khi backend/ bị gỡ
----------------------------------------------
App chạy hoàn toàn trên máy nên không cần FastAPI, và mọi logic thuật toán đã
được port sang Dart + khóa bằng fixture trong `app/test/fixtures/`. Nhưng RIÊNG
bước vá metadata Piper thì không có chỗ khác ghi lại: model `vi_VN-vais1000-medium`
export từ piper 1.0 thiếu `sample_rate`/`n_speakers`/`language`/`voice`/`frontend`
trong custom_metadata, sherpa-onnx đọc trực tiếp từ đồ thị ONNX nên thiếu là chết
("Failed to set eSpeak-ng voice" / "'sample_rate' does not exist"). Đổi sang giọng
Piper khác là phải vá lại y như đây, nên giữ file này làm công cụ + tài liệu.

Model gốc KHÔNG nằm trong repo (quá nặng). Muốn chạy lại script, đặt chúng vào
`model_sources/` cạnh thư mục app:
  model_sources/yolov8n.onnx            (ultralytics YOLOv8n, export ONNX opset 12)
  model_sources/piper/vi_VN-vais1000-medium.onnx      (HuggingFace rhasspy/piper-voices)
  model_sources/piper/vi_VN-vais1000-medium.onnx.json
  model_sources/espeak-ng-data/         (lấy từ pip install piper-tts)
  model_sources/samples/                (bus.jpg, zidane.jpg - hoặc để trống:
                                         script tự lấy từ gói ultralytics đã cài)

Cutter espeak-ng-data: thư mục gốc 18.2 MB / 373 file, phần lớn là từ điển của
ngôn ngữ khác. Tiếng Việt + bản dự phòng tiếng Anh chỉ cần phon* + intonations +
vi_dict + en_dict + lang/aav/vi* + lang/gmw/en* => còn ~1 MB. App chỉ nói tiếng Việt/Anh nên phần thừa vô dụng.

Dependencies (python, chỉ cho dev): `pip install onnx numpy ultralytics`.
"""
from __future__ import annotations

import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]  # d:/STEM_1
APP = ROOT / "app"
SRC = ROOT / "model_sources"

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
    # en_dict KHÔNG phải cho riêng chế độ tiếng Anh: espeak-ng luôn nạp `en` làm
    # bản dự phòng khi gặp âm tiết lạ. Thiếu nó, mỗi câu nói in một dòng
    # "Can't read dictionary file: .../en_dict" vào stderr và app nói tiếng Anh
    # (Language.en trong Cài đặt) hoàn toàn hỏng. 164 KB -> đáng.
    "en_dict",
]
ESSENTIAL_LANG = [
    "aav/vi",
    "aav/vi-VN-x-central",
    "aav/vi-VN-x-south",
    "gmw/en",
    "gmw/en-US",
]


def size_mb(p: Path) -> float:
    return p.stat().st_size / 1e6


def rel(p: Path) -> str:
    return str(p.relative_to(ROOT))


def _fresh(src: Path, dst: Path) -> bool:
    return not dst.exists() or dst.stat().st_mtime < src.stat().st_mtime


def _missing(name: str, hint: str) -> None:
    print(f"  BO QUA: khong co {name} - {hint}")


def stage_yolo() -> None:
    """YOLO26m (COCO) + YOLO26s (Objects365) + YOLO26m-VN + Depth Anything V2 Small."""
    dst_dir = APP / "assets" / "models"
    dst_dir.mkdir(parents=True, exist_ok=True)
    for name in (
        "yolo26m.onnx",
        "yolo26s_o365.onnx",
        "yolo26m_vn.onnx",
        "depth_anything_v2_small.onnx",
    ):
        src = SRC / name
        dst = dst_dir / name
        if not src.exists():
            if dst.exists():
                print(f"model  : giu nguyen {name} ({size_mb(dst):.1f} MB)")
                continue
            if name == "depth_anything_v2_small.onnx":
                _missing(name, "chay python tool/export_depth_anything_v2.py de tao model ONNX")
            elif name == "yolo26m_vn.onnx":
                _missing(name, "fine-tune bang tool/vn_street_finetune/train_yolo26m_vn.py (tuy chon)")
            else:
                _missing(name, "chay python tool/export_yolo26.py de tao model ONNX")
            continue
        if _fresh(src, dst):
            shutil.copyfile(src, dst)
        print(f"model  : {size_mb(dst):6.1f} MB -> {rel(dst)}")


def find_espeak_data() -> Path | None:
    """Tìm thư mục espeak-ng-data gốc: model_sources/, rồi cache dev `tts/.venv/`.

    Cache dev không nằm trong repo (2 GB venv của piper-tts) nhưng tiện khi tái
    tạo asset trên chính máy đã tải giọng nói.
    """
    for base in (SRC, ROOT / "tts"):
        if not base.is_dir():
            continue
        direct = base / "espeak-ng-data"
        if (direct / "phontab").exists():
            return direct
        for cand in base.rglob("espeak-ng-data"):
            if (cand / "phontab").exists():
                return cand
    return None


def stage_espeak() -> None:
    src = find_espeak_data()
    dst = APP / "assets" / "tts" / "espeak-ng-data"
    if src is None:
        if dst.is_dir() and (dst / "phontab").exists():
            print(f"espeak : giu nguyen ban da cat ({len(list(dst.rglob('*')))} file)")
            return
        _missing("espeak-ng-data", "pip install piper-tts roi copy vao model_sources/")
        return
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


def stage_voice() -> None:
    dst = APP / "assets" / "tts"
    dst.mkdir(parents=True, exist_ok=True)
    onnx_src = SRC / "piper" / f"{VOICE}.onnx"
    conf_src = SRC / "piper" / f"{VOICE}.onnx.json"
    target = dst / f"{VOICE}.onnx"
    stamp = dst / f"{VOICE}.sherpa-meta.json"

    if not onnx_src.exists() or not conf_src.exists():
        if target.exists():
            print(f"voice  : giữ nguyên bản đã vá ({size_mb(target):.1f} MB)")
            return
        _missing(f"piper/{VOICE}.onnx[.json]", "tải từ HuggingFace rhasspy/piper-voices")
        return

    # copyfile không giữ mtime nên so mtime suông là không đủ: ghi thêm dấu
    # riêng của lần vá để chạy lại script nhiều lần không phá model đã vá
    src_fp = f"{onnx_src.stat().st_size}:{int(onnx_src.stat().st_mtime)}:schema{PATCH_SCHEMA}"
    done = stamp.exists() and stamp.read_text(encoding="utf-8") == src_fp
    if not done or not target.exists():
        patch_piper_metadata(onnx_src, conf_src, target)
        stamp.write_text(src_fp, encoding="utf-8")
    print(f"voice  : {size_mb(target):6.1f} MB -> {rel(target)} "
          f"(metadata sherpa: {'giữ nguyên' if done else 'vừa vá'})")

    conf_target = dst / f"{VOICE}.onnx.json"
    if _fresh(conf_src, conf_target):
        shutil.copyfile(conf_src, conf_target)
    tok = dst / f"{VOICE}.tokens.txt"
    tok.write_text(_sherpa_tokens_txt(conf_src), encoding="utf-8", newline="\n")
    print(f"tokens : {tok.stat().st_size} byte -> {rel(tok)}")


def stage_samples() -> None:
    """Ảnh mẫu cho chế độ phát lại trên Windows desktop (không có camera).

    Ưu tiên `model_sources/samples/`, không có thì lấy từ gói ultralytics đã cài
    để khỏi tải từ mạng: bus.jpg có người + xe buýt, zidane.jpg có hai người rất
    gần - đủ để nghiệm cả ba mức cảnh báo.
    """
    dst = APP / "assets" / "samples"
    dst.mkdir(parents=True, exist_ok=True)
    sources = [SRC / "samples"]
    try:
        import ultralytics

        sources.append(Path(ultralytics.__file__).parent / "assets")
    except Exception:
        pass
    got = 0
    for name in ("bus.jpg", "zidane.jpg"):
        target = dst / name
        if target.exists():
            got += 1
            continue
        for base in sources:
            f = base / name
            if f.exists():
                shutil.copyfile(f, target)
                got += 1
                break
    print(f"samples: {got} ảnh mẫu -> {rel(dst)}")


def write_stamp() -> None:
    """Ghi dấu vết để app báo lỗi dễ thương khi thiếu asset."""
    stamp = APP / "assets" / "tts" / "MANIFEST.txt"
    stamp.write_text(
        "Piper voice : vi_VN-vais1000-medium (medium, 22050 Hz, 1 speaker)\n"
        "Nguồn       : HuggingFace rhasspy/piper-voices\n"
        "espeak-ng   : bản cắt riêng cho tiếng Việt\n"
        "Tái tạo     : python app/tool/stage_app_assets.py (model gốc đặt ở model_sources/)\n",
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
    print(f" total : {total / 1e6:.1f} MB trong app/assets")
    print(f" nguon : {rel(SRC)} ({'có' if SRC.is_dir() else 'chưa có - bỏ qua các bước cần model gốc'})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
