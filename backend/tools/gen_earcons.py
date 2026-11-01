"""Sinh âm báo hiệu (earcon) bằng stdlib thuần - không cần ffmpeg hay thư viện audio.

Earcon ngắn (<= 400 ms) đi trước câu TTS để người dùng nhận ra *cấp độ* nguy hiểm
trước khi kịp nghe nội dung. Âm được thiết kế:
  - khác nhau rõ rệt về cao độ + nhịp, không chỉ về cường độ,
  - có fade in/out để không bị "bụp" khi phát,
  - mẫu 22.05 kHz mono 16-bit: mọi Android/iOS đều phát mượt, dung lượng nhỏ.

Chạy:  python tools/gen_earcons.py            -> mobile/assets/sounds/*.wav
"""
from __future__ import annotations

import math
import os
import wave
from pathlib import Path

SAMPLE_RATE = 22050
ROOT = Path(__file__).resolve().parents[1]
OUT_DIR = ROOT.parent / "mobile" / "assets" / "sounds"


def _envelope(n: int, attack: float = 0.008, release: float = 0.02) -> list[float]:
    """Linear fade in/out (giây) để cắt tiếng click ở biên."""
    a = max(1, int(attack * SAMPLE_RATE))
    r = max(1, int(release * SAMPLE_RATE))
    env = [1.0] * n
    for i in range(min(a, n)):
        env[i] = i / a
    for i in range(min(r, n)):
        env[n - 1 - i] = min(env[n - 1 - i], i / r)
    return env


def tone(freq: float, dur_s: float, amp: float = 0.6, *, sweep_to: float | None = None,
         harmonic: float = 0.0) -> list[float]:
    """Một nốt sin (có thể trượt cao độ) + một phần sóng hài bậc 2 cho 'sắc' hơn."""
    n = int(dur_s * SAMPLE_RATE)
    out: list[float] = []
    for i in range(n):
        t = i / SAMPLE_RATE
        frac = i / max(1, n - 1)
        f = freq if sweep_to is None else freq + (sweep_to - freq) * frac
        s = math.sin(2 * math.pi * f * t)
        if harmonic:
            s += harmonic * math.sin(2 * math.pi * 2 * f * t)
        out.append(s)
    env = _envelope(n)
    return [amp * s * e for s, e in zip(out, env)]


def silence(dur_s: float) -> list[float]:
    return [0.0] * int(dur_s * SAMPLE_RATE)


def concat(*parts: list[float]) -> list[float]:
    out: list[float] = []
    for p in parts:
        out.extend(p)
    return out


def beeps(freq: float, count: int, on_s: float, off_s: float, amp: float,
          *, sweep_to: float | None = None) -> list[float]:
    one = tone(freq, on_s, amp, sweep_to=sweep_to)
    parts: list[list[float]] = []
    for k in range(count):
        parts.append(one)
        if k < count - 1:
            parts.append(silence(off_s))
    return concat(*parts)


def normalise(samples: list[float], peak: float = 0.85) -> list[float]:
    m = max((abs(s) for s in samples), default=0.0)
    if m <= 1e-9:
        return samples
    k = peak / m
    return [s * k for s in samples]


def write_wav(path: Path, samples: list[float], gain: float = 1.0) -> None:
    data = normalise([s * gain for s in samples])
    frames = bytearray()
    for s in data:
        v = int(max(-1.0, min(1.0, s)) * 32767)
        frames += v.to_bytes(2, byteorder="little", signed=True)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SAMPLE_RATE)
        w.writeframes(bytes(frames))


def build() -> dict[str, list[float]]:
    """Bộ âm ký hiệu theo mức rủi ro - khớp Tier trong app/vision/risk.py."""
    return {
        # 1 tiếng cao nhẹ: "có thông tin", không giật mình
        "info": tone(880.0, 0.13, 0.42, harmonic=0.15),
        # 2 tiếng vừa: "cẩn thận"
        "warn": concat(beeps(700.0, 2, 0.12, 0.07, 0.62, sweep_to=760.0)),
        # 3 tiếng cao, dồn: "dừng lại ngay"
        "critical": concat(beeps(1180.0, 3, 0.09, 0.05, 0.85)),
        # trượt xuống: "hết vật cản, đi tiếp được"
        "clear": tone(560.0, 0.20, 0.40, sweep_to=330.0),
        # siêu ngắn, rất nhỏ: heartbeat cho biết app còn sống
        "heartbeat": tone(300.0, 0.05, 0.16),
        # mở/đầu phiên
        "start": concat(tone(520.0, 0.10, 0.5), tone(780.0, 0.12, 0.5)),
        # kết thúc
        "stop": concat(tone(780.0, 0.10, 0.5), tone(420.0, 0.14, 0.5)),
        # mất kết nối server
        "offline": concat(tone(440.0, 0.14, 0.55), silence(0.08), tone(300.0, 0.18, 0.55)),
    }


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    total = 0
    for name, samples in build().items():
        path = OUT_DIR / f"{name}.wav"
        write_wav(path, samples)
        total += path.stat().st_size
        print(f"  {path.name:<12} {len(samples)/SAMPLE_RATE*1000:5.0f} ms  {path.stat().st_size/1024:6.1f} KB")
    print(f"\nOK -> {OUT_DIR}  (tổng {total/1024:.1f} KB)")
    print("Đổi tên file nếu muốn: critical.wav dùng cho Tier.CRITICAL, warn.wav cho WARNING, ...")


if __name__ == "__main__":
    main()
