"""Smoke test of installed models using synthetic images, without camera access."""
import json
import struct
import subprocess
import sys
from pathlib import Path

import cv2
import numpy as np

resources = Path(sys.argv[1])
frames = bytearray()
for value in (0, 180):
    ok, encoded = cv2.imencode(".jpg", np.full((480, 640, 3), value, np.uint8))
    assert ok
    frames += struct.pack(">I", len(encoded)) + encoded.tobytes()
output = subprocess.check_output([sys.executable, "-I", "-B", resources / "face.py"], input=frames)
assert [json.loads(line)["state"] for line in output.splitlines()] == ["dark", "empty"]
model = cv2.FaceRecognizerSF.create(str(resources / "sface.onnx"), "")
assert model.feature(np.full((112, 112, 3), 100, np.uint8)).size == 128
print("OpenCV: dark frame, empty frame, 128-component embedding: OK")
