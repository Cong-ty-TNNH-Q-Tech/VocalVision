"""Sinh gói giọng nói tự nhiên VieNeu-TTS v3 Turbo (24 kHz 16-bit PCM Studio) cho Frontend.

Chạy:
  d:/STEM_1/tts/.venv/Scripts/python.exe app/tool/build_vieneu_voicepack.py

Đầu ra:
  app/assets/tts/vieneu_voicepack.bin   (âm thanh 24 kHz 16-bit PCM Little-Endian trong trẻo 100%, không nhiễu lượng tử u-law)
  app/assets/tts/vieneu_voicepack.json  (chỉ mục offset/length theo byte cho câu nguyên vẹn & mệnh đề ghép)
"""
from __future__ import annotations

import json
import os
import re
import sys
import time
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

import numpy as np
import soxr

os.environ.setdefault("HF_HOME", r"d:\STEM_1\tts\.hf")
os.environ.setdefault("HF_HUB_OFFLINE", "1")

from vieneu import Vieneu
from vieneu._v3_turbo_engine.onnx_runtime_lite import OnnxV3LiteEngine

ROOT = Path(__file__).resolve().parents[2]
MODEL_CODEC = ROOT / "tts" / "model" / "codec"
MODEL_TURBO = ROOT / "tts" / "model" / "turbo" / "onnx_update"
OUT_DIR = ROOT / "app" / "assets" / "tts"
OUT_BIN = OUT_DIR / "vieneu_voicepack.bin"
OUT_JSON = OUT_DIR / "vieneu_voicepack.json"

TARGET_SR = 24000
VOICE_NAME = "Ngọc Huyền"

# 1. Các câu nguyên vẹn (UI, Consent, Help, Cảnh báo phổ biến nhất)
FULL_SENTENCES: list[str] = [
    "Đã qua.",
    "Không thấy vật cản.",
    "Ứng dụng chỉ hỗ trợ nhận biết, không đảm bảo an toàn. Gậy vẫn là công cụ chính.",
    "Chế độ kiểm tra: đang dùng ảnh mẫu, không phát hiện vật cản thật.",
    "VocalVision là kính hỗ trợ, không thay thế gậy dò đường.",
    "App cần ánh sáng, và camera phải hướng về phía trước.",
    "App không nhìn thấy kính, vũng nước, bậc xuống, hay vật sát chân.",
    "Khoảng cách chỉ là ước lượng. Hãy đi chậm và giữ gậy dò đường.",
    "App không gửi dữ liệu nào đi đâu. Mọi thứ chạy trong máy.",
    "Bấm nút bên dưới để bắt đầu.",
    "Cầm máy ngang tầm ngực, ống kính hướng thẳng về phía trước.",
    "Đừng để tay che ống kính. Đừng đeo túi đè lên camera.",
    "Dừng lại nghĩa là đứng yên ngay, giăng gậy ra trước.",
    "Cẩn thận nghĩa là giảm tốc độ và dò hai bên.",
    "Chạm vào màn hình để nghe mô tả trước mặt.",
    "App im khi không có vật nào trong sáu mét, hoặc khi bạn tắt tiếng.",
    "Nếu im lâu, một nhịp rung nhẹ báo app vẫn đang quét.",
    "App chạy mô hình liên tục nên nóng và tốn pin hơn app thường.",
    "Đi dài nên mang sạc dự phòng.",
    "Không nghe thấy tiếng: kiểm tra nút im lặng và âm lượng.",
    'App nói "chưa được cấp quyền camera": vào Cài đặt ứng dụng cho phép camera.',
    "App báo thiếu giọng nói: cài lại app để lấy bộ giọng nói.",
    "Cẩn thận. Người phía trước, cách hai bước. Dừng lại. Xe máy đang tới rất nhanh.",
    "Cẩn thận. Người phía trước, cách hai bước.",
    "Cẩn thận. Người bên trái, cách hai bước.",
    "Cẩn thận. Người bên phải, cách hai bước.",
    "Cẩn thận. Xe đạp bên trái, cách hai bước.",
    "Dừng lại. Người phía trước, rất gần.",
    "Dừng lại. Xe máy phía trước, đang tới rất nhanh.",
    "Dừng lại. Xe máy đang tới rất nhanh.",
    "Dừng lại. Xe máy phía trước, rất gần.",
    "Dừng lại. Ô tô phía trước, đang tới rất nhanh.",
    "Dừng lại. Ô tô phía trước, rất gần.",
    "Dừng lại. Ô tô bên phải, rất gần.",
    "Dừng lại. Xe đạp phía trước, đang tới rất nhanh.",
    "Cẩn thận. Xe máy phía trước, cách hai bước.",
    "Cẩn thận. Ô tô phía trước, cách hai bước.",
    "Đã bật tiếng.",
    "Đã đặt lại cài đặt mặc định.",
    "Đã dừng canh đường.",
    "Ứng dụng đang không quét.",
    "Kiểm tra. Đây là giọng nói của ứng dụng.",
    "Được. Hãy cầm máy ngang tầm ngực, camera hướng về phía trước.",
    "Chưa nghe rõ câu lệnh.",
    "Thiết bị không hỗ trợ nhận diện giọng nói.",
    "Đèn đỏ phía trước. Hãy chờ.",
    "Đèn vàng phía trước. Hãy chờ.",
    "Đèn xanh phía trước. Hãy nghe xe trước khi qua.",
    "Có thể có vạch qua đường phía trước.",
    "Đã bật báo đèn giao thông.",
]

# 2. Các mệnh đề thành phần để ghép 100% tổ hợp câu trong phrasing.dart
CLAUSE_ITEMS: list[tuple[str, str]] = [
    # Mào đầu
    ("dừng lại", "Dừng lại."),
    ("cẩn thận", "Cẩn thận."),
    # Dạng vật cản
    ("vật cản trên cao", "Vật cản trên cao,"),
    ("trên cao", "Trên cao,"),
    ("vật thấp", "Vật thấp,"),
    # Mở đầu câu tóm tắt (summarize)
    ("một vật cản", "Một vật cản:"),
    ("hai vật cản", "Hai vật cản:"),
    ("ba vật cản", "Ba vật cản:"),
    # Khoảng cách & chuyển động (đuôi câu)
    ("đang tới rất nhanh", "đang tới rất nhanh."),
    ("đang tới", "đang tới."),
    ("rất gần", "rất gần."),
    ("cách hai bước", "cách hai bước."),
    ("phía xa", "phía xa."),
    # Hướng đứng riêng
    ("phía trước", "phía trước,"),
    ("bên trái", "bên trái,"),
    ("bên phải", "bên phải,"),
]

TOP_CLASSES = [
    "người",
    "xe máy",
    "ô tô",
    "xe đạp",
    "xe buýt",
    "xe tải",
    "cái ghế",
    "cái bàn",
    "ghế sofa",
    "cái giường",
    "con chó",
    "con mèo",
    "chậu cây",
    "vật cản",
]

ALL_CLASSES = [
    "người",
    "xe đạp",
    "ô tô",
    "xe máy",
    "xe buýt",
    "tàu hoả",
    "xe tải",
    "trụ cứu hoả",
    "cột thu phí",
    "ghế băng",
    "con mèo",
    "con chó",
    "con ngựa",
    "con cừu",
    "con bò",
    "con voi",
    "con gấu",
    "ngựa vằn",
    "hươu cao cổ",
    "ba lô",
    "cái ô",
    "túi xách",
    "va li",
    "quả bóng",
    "gậy bóng chày",
    "ván trượt pa-tin",
    "ván trượt",
    "cái chai",
    "cái ghế",
    "ghế sofa",
    "cái giường",
    "cái bàn",
    "laptop",
    "chậu cây",
    "tủ lạnh",
    "bồn cầu",
    "tivi",
    "vật cản",
]

ZONES = ["phía trước", "bên trái", "bên phải"]


def norm_key(text: str) -> str:
    t = text.strip().lower()
    t = re.sub(r'[.!?,;:"\'()]', " ", t)
    t = re.sub(r"\s+", " ", t).strip()
    return t


def linear_to_pcm16le(samples: np.ndarray) -> bytes:
    """Mã hóa mảng float32 [-1.0, 1.0] sang PCM 16-bit Little-Endian chuẩn phòng thu (0% nhiễu rè u-law)."""
    x = np.clip(samples, -1.0, 1.0)
    pcm16 = np.round(x * 32767.0).astype("<i2")
    return pcm16.tobytes()


def clean_and_resample(wav_in: np.ndarray, sr_in: int = 24000) -> np.ndarray:
    wav = np.asarray(wav_in, dtype=np.float32).reshape(-1)
    # Khử DC offset
    if wav.size > 0:
        wav = wav - float(np.mean(wav))
    if sr_in != TARGET_SR:
        wav = soxr.resample(wav, sr_in, TARGET_SR, quality="VHQ")
    # Bộ lọc làm mượt âm gió tần số siêu cao (tránh chói/rè trên loa máy ảo Android)
    if wav.size > 4:
        kernel = np.array([0.12, 0.76, 0.12], dtype=np.float32)
        wav = np.convolve(wav, kernel, mode="same")
    # Cắt khoảng lặng hai đầu để khi ghép mệnh đề không bị trễ nhịp
    idx = np.flatnonzero(np.abs(wav) > 0.007)
    if idx.size > 0:
        pad = int(0.018 * TARGET_SR)  # giữ 18 ms tự nhiên hai đầu
        start = max(0, int(idx[0]) - pad)
        end = min(len(wav), int(idx[-1]) + pad)
        wav = wav[start:end]
    # Chuẩn hóa biên độ đỉnh về 0.80 (-1.9 dBFS headroom chống rè/clipping trên AudioTrack)
    peak = float(np.max(np.abs(wav))) if wav.size > 0 else 0.0
    if peak > 1e-4:
        wav = wav * (0.80 / peak)
    # Fade-in / fade-out 12 ms hình cosine mượt tuyệt đối chống tiếng bụp khi nối câu
    fade = min(int(0.012 * TARGET_SR), len(wav) // 4)
    if fade > 1:
        t = np.linspace(0.0, np.pi, fade, dtype=np.float32)
        ramp = 0.5 * (1.0 - np.cos(t))
        wav[:fade] *= ramp
        wav[-fade:] *= ramp[::-1]
    return wav


def main() -> int:
    OnnxV3LiteEngine._fetch = staticmethod(
        lambda repo, files, sub=None: MODEL_CODEC if sub is None else MODEL_TURBO
    )
    t0 = time.perf_counter()
    tts = Vieneu(
        mode="v3turbo",
        onnx_dir=str(MODEL_TURBO),
        threads=8,
        babble_retries=1,
    )
    print(f"Đã nạp VieNeu-TTS v3 Turbo trong {time.perf_counter() - t0:.2f}s (sr={tts.sample_rate})")

    clauses = list(CLAUSE_ITEMS)
    for c in TOP_CLASSES:
        for z in ZONES:
            key = f"{c} {z}"
            spoken = f"{c.capitalize()} {z},"
            clauses.append((key, spoken))
    for c in ALL_CLASSES:
        clauses.append((c, f"{c.capitalize()},"))

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    blob = bytearray()
    sentence_index: dict[str, list[int]] = {}
    clause_index: dict[str, list[int]] = {}

    total_items = len(FULL_SENTENCES) + len(clauses)
    done = 0

    for text in FULL_SENTENCES:
        done += 1
        k = norm_key(text)
        if k in sentence_index:
            continue
        t1 = time.perf_counter()
        raw = tts.infer(text, voice=VOICE_NAME)
        wav = clean_and_resample(raw, tts.sample_rate)
        encoded = linear_to_pcm16le(wav)
        offset = len(blob)
        blob.extend(encoded)
        sentence_index[k] = [offset, len(encoded)]
        print(
            f"[{done:3d}/{total_items}] sentence {len(wav)/TARGET_SR:4.2f}s "
            f"({time.perf_counter()-t1:4.2f}s): {text[:55]}"
        )

    for key, spoken in clauses:
        done += 1
        k = norm_key(key)
        if k in clause_index:
            continue
        t1 = time.perf_counter()
        raw = tts.infer(spoken, voice=VOICE_NAME)
        wav = clean_and_resample(raw, tts.sample_rate)
        encoded = linear_to_pcm16le(wav)
        offset = len(blob)
        blob.extend(encoded)
        clause_index[k] = [offset, len(encoded)]
        print(
            f"[{done:3d}/{total_items}] clause   {len(wav)/TARGET_SR:4.2f}s "
            f"({time.perf_counter()-t1:4.2f}s): {k}"
        )

    OUT_BIN.write_bytes(bytes(blob))
    meta = {
        "version": 2,
        "voice": VOICE_NAME,
        "engine": "VieNeu-TTS-v3-Turbo",
        "sampleRate": TARGET_SR,
        "encoding": "pcm16le",
        "sentences": sentence_index,
        "clauses": clause_index,
    }
    OUT_JSON.write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(
        f"\nHoàn tất trong {time.perf_counter() - t0:.1f}s! "
        f"Đã ghi {OUT_BIN.name} ({len(blob) / 1e6:.2f} MB) và {OUT_JSON.name} "
        f"({len(sentence_index)} câu, {len(clause_index)} mệnh đề)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
