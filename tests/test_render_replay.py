import gzip
import json

import cv2
import numpy as np

from models import JobRequest
from pipeline.render_replay import REPLAY_FILENAME, rerender, write_render_replay
from pipeline.video_writer import VideoWriter


def test_history_can_rerender_two_camera_video_from_saved_observations(tmp_path):
    videos = [tmp_path / "camera1.mp4", tmp_path / "camera2.mp4"]
    points = [{"x": x, "y": y} for x, y in ((0, 0), (1, 0), (0, 1), (1, 1))]
    for source in videos:
        writer = VideoWriter(source, 5, (160, 90))
        for _ in range(3):
            writer.write(np.full((90, 160, 3), 100, np.uint8))
        writer.release()

    req = JobRequest.model_validate({
        "venue": {"widthM": 10, "heightM": 6}, "options": {"blurPeople": False},
        "cameras": [{"videoPath": str(source), "label": source.stem,
                     "imagePoints": points, "planePoints": points} for source in videos],
    })
    raw = np.asarray([[15, 10, 45, 75, 0.8]], dtype=float)
    detected = [{"fps": 5, "total": 3, "frame_w": 160, "frame_h": 90, "stride": 1,
                 "dets": [(i, i / 5, raw) for i in range(3)]} for _ in videos]
    tracked = [{"per_frame": {0: [(11, 15, 10, 45, 75, 0.8)]}},
               {"per_frame": {1: [(18, 15, 10, 45, 75, 0.8)]}}]
    history = tmp_path / "history"
    history.mkdir()
    replay = history / REPLAY_FILENAME
    write_render_replay(replay, req, 5, detected, tracked, {(0, 11): 3, (1, 18): 3}, "test")
    with gzip.open(replay, "rt", encoding="utf-8") as file:
        header = json.loads(next(file))
        records = [json.loads(line) for line in file]
    assert header["idMap"] == [[0, 11, 3], [1, 18, 3]]
    assert len(records) == 6
    assert records[0] == [0, 0, 0.0, raw.tolist(), [[11, 15, 10, 45, 75, 0.8]]]
    assert records[2][-1] == []
    (history / "trajectories.csv").write_text("t,id,x,y,identityScore,identityLevel\n0,3,2,3,,high\n0.2,3,4,3,,high\n")

    output = tmp_path / "replay"
    rerender(history, output, videos)
    video = cv2.VideoCapture(str(output / "combined.mp4"))
    ok, first = video.read()
    video.release()
    assert ok and first.shape[:2] == (540, 960)
    assert (output / "path.mp4").is_file()
    assert json.loads((output / "heatmap_grid.json").read_text())["observationCount"] == 2
