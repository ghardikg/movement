"""Runs Google's MediaPipe Pose Landmarker over a trackbench clip and writes <name>.json next to it.

usage: mediapipe_bench.py <clip dir> <model.task> <name>
Needs `pip install mediapipe`. Development only, not part of the app.
"""
import json, sys, time
from pathlib import Path
import mediapipe as mp
from mediapipe.tasks.python import BaseOptions, vision

clip, model, name = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
# Our joint number -> MediaPipe landmark. Neck and root are midpoints, as in Apple's layout.
ONE = {0: 0, 2: 11, 3: 12, 4: 13, 5: 14, 6: 15, 7: 16, 9: 23, 10: 24, 11: 25, 12: 26, 13: 27, 14: 28}
MID = {1: (11, 12), 8: (23, 24)}
options = vision.PoseLandmarkerOptions(base_options=BaseOptions(model_asset_path=model),
                                       running_mode=vision.RunningMode.VIDEO, num_poses=2)
out, ms = [], []
with vision.PoseLandmarker.create_from_options(options) as detector:
    for i, path in enumerate(sorted(clip.glob("*.png"))):
        image = mp.Image.create_from_file(str(path))
        if image.channels == 4:
            image = mp.Image(image_format=mp.ImageFormat.SRGB, data=image.numpy_view()[:, :, :3].copy())
        start = time.perf_counter()
        result = detector.detect_for_video(image, int(i * 1000 / 60))
        ms.append((time.perf_counter() - start) * 1000)
        aspect = image.width / image.height
        people = []
        for lm in result.pose_landmarks:
            def point(k): return [(1 - lm[k].x) * aspect, lm[k].y, lm[k].visibility]
            person = {str(j): point(k) for j, k in ONE.items()}
            for j, (a, b) in MID.items():
                person[str(j)] = [(u + v) / 2 for u, v in zip(point(a), point(b))]
            people.append(person)
        out.append(people)
(clip / f"{name}.json").write_text(json.dumps(out))
ms.sort()
print(f"{clip.name} / {name} on this Mac (CPU): median {ms[len(ms)//2]:.1f} ms, 95% {ms[len(ms)*95//100]:.1f} ms per frame")
