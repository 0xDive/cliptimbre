"""Opt-in expression changes in the marked webcam overlay of recorded footage."""
from __future__ import annotations

from collections import deque
import numpy as np

DETECTOR = ("face_detection_yunet_2023mar.onnx", "opencv/face_detection_yunet",
            "3cc26e7f1014a5ee5d74a42acee58bafc9d0a310")
EXPRESSION = ("facial_expression_recognition_mobilefacenet_2022july.onnx",
              "opencv/facial_expression_recognition", "b473270576eabddaacffd08adb4bed27b3fc54e6")
# Standard five-point layout for 112 px aligned inputs.
TARGET = np.array([[38.2946, 51.6963], [73.5318, 51.5014], [56.0252, 71.7366],
                   [41.5493, 92.3655], [70.7299, 92.2041]])
GRID = np.indices((112, 112))[::-1].transpose(1, 2, 0)
TILE = 320


def _align(rgb, points):
    # Least squares rotation, scale and translation from the model grid into the crop.
    ref = TARGET - TARGET.mean(axis=0)
    face = points - points.mean(axis=0)
    a = (ref*face).sum()
    b = (ref[:, 0]*face[:, 1] - ref[:, 1]*face[:, 0]).sum()
    transform = np.array([[a, b], [-b, a]]) / (ref*ref).sum()
    xy = (GRID - TARGET.mean(axis=0)) @ transform + points.mean(axis=0)
    x, y = np.clip(np.rint(xy), 0, TILE-1).astype(int).transpose(2, 0, 1)
    return (rgb[y, x].astype(np.float32)/127.5 - 1).transpose(2, 0, 1)[None]


class Webcam:
    """Process four time samples per detector call. Do not retain face images."""
    def __init__(self):
        import onnxruntime as rt
        from semantic_search import model_file
        options = rt.SessionOptions()
        options.intra_op_num_threads = 2
        options.log_severity_level = 3
        self.detector, self.expression = (
            rt.InferenceSession(model_file(*args), options, providers=["CPUExecutionProvider"])
            for args in (DETECTOR, EXPRESSION))

    def predict(self, crops):
        canvas = np.zeros((2*TILE, 2*TILE, 3), dtype=np.uint8)
        for i, crop in enumerate(crops):
            x, y = i%2*TILE, i//2*TILE
            canvas[y:y+TILE, x:x+TILE] = crop
        bgr = canvas[:, :, ::-1].transpose(2, 0, 1)[None].astype(np.float32)
        outputs = self.detector.run(None, {"input": bgr})
        maps = {node.name: value[0] for node, value in zip(self.detector.get_outputs(), outputs)}
        faces = [[] for _ in crops]
        for stride in (8, 16, 32):
            scores = (maps[f"cls_{stride}"] * maps[f"obj_{stride}"]).ravel()
            columns = 2*TILE//stride
            for index in np.flatnonzero(scores > .82**2):
                anchor = np.array([index%columns, index//columns])
                points = (maps[f"kps_{stride}"][index].reshape(5, 2) + anchor)*stride
                col, row = np.floor(points.mean(axis=0)/TILE).astype(int)
                slot = 2*row+col
                points -= np.array([col, row])*TILE
                if col not in (0, 1) or row not in (0, 1) or slot >= len(crops):
                    continue
                if points.min() < 0 or points.max() >= TILE or points[1, 0]-points[0, 0] < 13:
                    continue
                faces[slot].append((scores[index], points))
        for crop, matches in zip(crops, faces):
            if not matches:
                yield None
                continue
            _, points = max(matches, key=lambda pair: pair[0])
            # Ambiguous crop with two different faces. Do not switch speakers.
            if any(np.linalg.norm(other.mean(0)-points.mean(0)) > 42 for _, other in matches):
                yield None
                continue
            logits = self.expression.run(None, {"data": _align(crop, points)})[0].ravel()
            values = np.exp(logits - logits.max())
            yield values / values.sum()


def changes(samples, fps):
    """Require a visible baseline, a rise and two consistent frames. Ignore a static smile."""
    history = deque(maxlen=int(6*fps))
    previous = None
    last = -10.
    for i, sample in enumerate(samples):
        if sample is not None and previous is not None:
            current = (previous+sample)/2
            label = int(current.argmax())
            t = (i-1)/fps
            baseline = [s for s in history if s is not None]
            if (label != 4 and len(baseline) >= 3 and t-last >= 3 and
                    min(previous[label], sample[label]) >= .35 and current[label] >= .68):
                delta = float(current[label]-np.median([s[label] for s in baseline]))
                if delta >= .38:
                    last = t
                    name = {3: "Smile", 6: "Surprised look"}.get(label, "Expression change")
                    yield dict(at=t, label=name, strength=round(delta, 3))
        history.append(previous)
        previous = sample
