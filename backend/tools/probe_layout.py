"""Xem 4 dòng đầu của tensor ONNX là toạ độ đã giải mã hay khoảng cách thô.

Chạy: python tools/probe_layout.py
"""
from __future__ import annotations

import sys
from pathlib import Path

import cv2
import numpy as np
import onnxruntime as ort

sys.path.insert(0, str(Path(__file__).resolve().parent))
from export_onnx import letterbox, to_tensor  # noqa: E402

import ultralytics  # noqa: E402

IMG = Path(ultralytics.__file__).parent / "assets" / "bus.jpg"
MODEL = Path(__file__).resolve().parents[1] / "models" / "yolov8n.onnx"

sess = ort.InferenceSession(str(MODEL), providers=["CPUExecutionProvider"])
bgr = cv2.imread(str(IMG))
lb, ratio, left, top = letterbox(bgr)
out = sess.run(None, {"images": to_tensor(lb)})[0][0]

scores = out[4:84].max(axis=0)
best = int(scores.argmax())
print("image        :", bgr.shape, "ratio", round(ratio, 4), "pad", left, top)
print("top anchor   :", best, "score", round(float(scores[best]), 4),
      "cls", int(out[4:84].argmax(axis=0)[best]))
print("rows 0..5    :", [round(float(v), 2) for v in out[:6, best]])
print("row mins     :", [round(float(out[i].min()), 2) for i in range(6)])
print("row maxs     :", [round(float(out[i].max()), 2) for i in range(6)])
n = int((scores >= 0.25).sum())
print("cells >=0.25 :", n)
for a in np.where(scores >= 0.25)[0][:8]:
    x, y, w, h = (float(v) for v in out[:4, int(a)])
    print(f"  a={int(a):5d} cls={int(out[4:84].argmax(axis=0)[a]):2d} "
          f"score={float(scores[a]):.3f} r0={x:8.2f} r1={y:8.2f} r2={w:8.2f} r3={h:8.2f}")
