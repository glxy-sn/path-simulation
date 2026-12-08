"""Save camera observations and rerender a History run without detection or tracking."""

import argparse
import csv
import gzip
import json
from collections import defaultdict
from pathlib import Path
from types import SimpleNamespace

import cv2

from .heatmap_grid import build_heatmap_grid
from .render import render_bbox_video, render_combined_video, render_path_video


REPLAY_FILENAME = "render_replay.jsonl.gz"


def write_render_replay(path, request, fps, detections, tracked, cam_to_global, detection_model):
    cameras = []
    for camera, detected in zip(request.cameras, detections, strict=True):
        metadata = camera.model_dump(exclude={"videoPath"})
        metadata.update(sourceFile=Path(camera.videoPath).name, sourceFps=detected["fps"],
                        sourceFrameCount=detected["total"], frameWidth=detected["frame_w"],
                        frameHeight=detected["frame_h"], stride=detected["stride"])
        cameras.append(metadata)
    manifest = {
        "schemaVersion": 1, "processingFps": fps, "detectionModel": detection_model,
        "venue": request.venue.model_dump(exclude={"floorPlanPath"}),
        "options": request.options.model_dump(), "cameras": cameras,
        "idMap": [[cam, int(local), int(gid)] for (cam, local), gid in sorted(cam_to_global.items())],
        "frameColumns": ["cameraIndex", "sourceFrameIndex", "tSeconds", "detections", "tracks"],
        "detectionColumns": ["x1", "y1", "x2", "y2", "confidence"],
        "trackColumns": ["localId", "x1", "y1", "x2", "y2", "confidence"],
        "coordinateUnits": "source-frame pixels",
    }
    temporary = path.with_suffix(".tmp")
    try:
        with gzip.open(temporary, "wt", encoding="utf-8", compresslevel=3) as file:
            file.write(json.dumps(manifest, separators=(",", ":"), allow_nan=False) + "\n")
            for index, (detected, tracked_camera) in enumerate(zip(detections, tracked, strict=True)):
                per_frame = tracked_camera["per_frame"]
                for frame, time, raw_boxes in detected["dets"]:
                    boxes = [[int(box[0]), *map(float, box[1:6])] for box in per_frame.get(frame, ())]
                    row = [index, frame, time, raw_boxes.tolist(), boxes]
                    file.write(json.dumps(row, separators=(",", ":"), allow_nan=False) + "\n")
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def _read_replay(path):
    with gzip.open(path, "rt", encoding="utf-8") as file:
        manifest = json.loads(next(file))
        if manifest.get("schemaVersion") != 1:
            raise ValueError("Unsupported replay schema")
        detections = [{"fps": camera["sourceFps"], "dets": []} for camera in manifest["cameras"]]
        tracked = [{"per_frame": {}} for _ in detections]
        for line in file:
            camera, frame, time, _, boxes = json.loads(line)
            detections[camera]["dets"].append((frame, time, None))
            if boxes:
                tracked[camera]["per_frame"][frame] = boxes
    return manifest, detections, tracked


def _read_trajectories(history):
    tracks = defaultdict(list)
    csv_path = history / "trajectories.csv"
    if csv_path.is_file():
        with csv_path.open(newline="", encoding="utf-8") as file:
            for row in csv.DictReader(file):
                tracks[int(row["id"])].append((float(row["t"]), float(row["x"]), float(row["y"])))
    else:
        import pandas as pd

        data = pd.read_parquet(history / "trajectories.parquet", columns=["id", "t", "x", "y"])
        for row in data.itertuples(index=False):
            tracks[int(row.id)].append((row.t, row.x, row.y))
    return tracks


def _camera_sources(cameras, videos):
    if len(videos) != len(cameras):
        expected = ", ".join(camera["sourceFile"] for camera in cameras)
        raise ValueError(f"Pass one --video per camera, in this order: {expected}")
    sources = []
    for camera, video in zip(cameras, videos, strict=True):
        capture = cv2.VideoCapture(str(video))
        try:
            shape = (int(capture.get(cv2.CAP_PROP_FRAME_WIDTH)), int(capture.get(cv2.CAP_PROP_FRAME_HEIGHT)))
            fps = capture.get(cv2.CAP_PROP_FPS)
            frames = int(capture.get(cv2.CAP_PROP_FRAME_COUNT))
            if (not capture.isOpened() or shape != (camera["frameWidth"], camera["frameHeight"])
                    or abs(fps - camera["sourceFps"]) > 0.01
                    or camera["sourceFrameCount"] and frames != camera["sourceFrameCount"]):
                raise ValueError(f"Frame size, rate, or count differs from the recorded source: {video}")
        finally:
            capture.release()
        sources.append(SimpleNamespace(videoPath=str(video), label=camera["label"],
                                       startSec=camera["startSec"], timeOffsetSec=camera["timeOffsetSec"]))
    return sources


def rerender(history, output, videos=(), *, floor_plan=None, visuals_only=False, blur=None):
    if visuals_only:
        with gzip.open(history / REPLAY_FILENAME, "rt", encoding="utf-8") as file:
            manifest = json.loads(next(file))
    else:
        manifest, detections, tracked = _read_replay(history / REPLAY_FILENAME)
    if manifest.get("schemaVersion") != 1:
        raise ValueError("Unsupported replay schema")
    if floor_plan is None:
        names = sorted(history.glob("floorplan.*"))
        floor_plan = names[0] if names else None
    if floor_plan is not None and not floor_plan.is_file():
        raise FileNotFoundError(floor_plan)
    tracks = _read_trajectories(history)
    venue = SimpleNamespace(**manifest["venue"])
    config = SimpleNamespace(PROC_FPS=manifest["processingFps"])
    if not visuals_only:
        cameras = _camera_sources(manifest["cameras"], videos)
    output.mkdir(parents=True)
    (output / "heatmap_grid.json").write_text(json.dumps(build_heatmap_grid(tracks, venue, config)), encoding="utf-8")
    render_path_video(tracks, venue, config, output / "path.mp4", bg_path=floor_plan)
    if visuals_only:
        return

    if blur is None:
        blur = manifest["options"]["blurPeople"]
    privacy = None
    if blur:
        from .privacy import PersonPrivacy

        privacy = PersonPrivacy("cpu")
    identity_map = {(camera, local): gid for camera, local, gid in manifest["idMap"]}
    if len(cameras) > 1:
        render_combined_video(cameras, detections, tracked, identity_map, {}, tracks, venue, config,
                              output / "combined.mp4", bg_path=floor_plan, privacy=privacy)
    else:
        render_bbox_video(cameras[0].videoPath, tracked[0], identity_map, {}, 0, config,
                          output / "overlay_0.mp4", privacy=privacy)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("history", type=Path, help="History folder for one run")
    parser.add_argument("output", type=Path, help="New output directory")
    parser.add_argument("--video", type=Path, action="append", default=[], help="Original camera source, repeat in import order")
    parser.add_argument("--floor-plan", type=Path, help="Override the saved floor plan")
    parser.add_argument("--visuals-only", action="store_true", help="Generate path video and heatmap grid without source footage")
    parser.add_argument("--blur", action=argparse.BooleanOptionalAction, default=None, help="Override the original render's privacy setting")
    args = parser.parse_args()
    try:
        rerender(args.history, args.output, args.video, floor_plan=args.floor_plan,
                 visuals_only=args.visuals_only, blur=args.blur)
    except (OSError, ValueError) as error:
        parser.exit(1, f"Render replay failed: {error}\n")


if __name__ == "__main__":
    main()
