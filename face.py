"""Local streaming inference. Each request is a length-prefixed JPEG."""
import json
import struct
import sys
from pathlib import Path

import cv2
import numpy as np

assets = Path(__file__).resolve().parent
detector = cv2.FaceDetectorYN.create(str(assets / "yunet.onnx"), "", (640, 480), 0.75)
model = cv2.FaceRecognizerSF.create(str(assets / "sface.onnx"), "")
cv2.setNumThreads(2)


def infer(jpeg):
    image = cv2.imdecode(np.frombuffer(jpeg, np.uint8), cv2.IMREAD_COLOR)
    if image is None:
        raise ValueError("invalid frame")
    if np.mean(image) < 18:
        return {"state": "dark"}
    detector.setInputSize((image.shape[1], image.shape[0]))
    _, faces = detector.detect(image)
    if faces is None:
        return {"state": "empty"}
    if len(faces) != 1:
        return {"state": "multiple"}
    if min(faces[0][2:4]) < 65:
        return {"state": "small"}
    feature = model.feature(model.alignCrop(image, faces[0])).flatten()
    feature /= np.linalg.norm(feature)
    return {"state": "face", "vector": feature.tolist()}


if __name__ == "__main__":
    stream = sys.stdin.buffer
    while header := stream.read(4):
        length, = struct.unpack(">I", header)
        if not 0 < length <= 4_000_000:
            raise ValueError("invalid length")
        print(json.dumps(infer(stream.read(length)), allow_nan=False), flush=True)
