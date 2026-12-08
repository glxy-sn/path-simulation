#!/usr/bin/env python3
"""Pixelate people in a video with the standalone privacy model.

This script intentionally does not import the analysis pipeline. It loads the
same local Torchvision DeepLabV3-MobileNetV3-Large checkpoint used by
``pipeline/privacy.py``, creates a person mask for each frame, and replaces
those pixels with a coarse mosaic.

Example:
    .venv-runtime/bin/python scripts/pixelate_video.py input.mp4 \\
        --output output_pixelated.mp4

The processed video is written without tracking boxes or IDs. Audio is kept
when ffmpeg is available. If ffmpeg is not installed, the output is still
written but it will not contain audio. The output keeps the input frame width,
height, FPS, and aspect ratio. The model's internal resize is never used as
the output video size.
"""

from __future__ import annotations

import argparse
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

import cv2
import numpy as np
import torch
from PIL import Image
from torchvision.models.segmentation import (
    DeepLabV3_MobileNet_V3_Large_Weights,
    deeplabv3_mobilenet_v3_large,
)


MODEL_FILENAME = "deeplabv3_mobilenet_v3_large-fc3c493d.pth"
DEFAULT_BLOCK_RATIO = 0.05
DEFAULT_MIN_BLOCK_PX = 10
DEFAULT_PERSON_THRESHOLD = 0.20
DEFAULT_BOUNDARY_RATIO = 0.005
DEFAULT_BATCH_SIZE = 2
DEFAULT_FPS = 25.0


def paint_person_mask(
    frame: np.ndarray,
    mask: np.ndarray,
    block_ratio: float = DEFAULT_BLOCK_RATIO,
    min_block_px: int = DEFAULT_MIN_BLOCK_PX,
    boundary_ratio: float = DEFAULT_BOUNDARY_RATIO,
) -> np.ndarray:
    """Apply the same coarse, slightly expanded mosaic as the pipeline."""
    mask = cv2.resize(
        mask.astype(np.uint8),
        (frame.shape[1], frame.shape[0]),
        interpolation=cv2.INTER_NEAREST,
    )

    radius = max(0, round(min(frame.shape[:2]) * boundary_ratio))
    kernel = cv2.getStructuringElement(
        cv2.MORPH_ELLIPSE,
        (radius * 2 + 1, radius * 2 + 1),
    )
    mask = cv2.dilate(mask, kernel).astype(bool)

    block = max(min_block_px, round(min(frame.shape[:2]) * block_ratio))
    small = cv2.resize(
        frame,
        (max(1, frame.shape[1] // block), max(1, frame.shape[0] // block)),
        interpolation=cv2.INTER_AREA,
    )
    mosaic = cv2.resize(
        small,
        (frame.shape[1], frame.shape[0]),
        interpolation=cv2.INTER_NEAREST,
    )

    result = frame.copy()
    result[mask] = mosaic[mask]
    return result


def resolve_device(requested: str) -> torch.device:
    """Resolve a requested device and fail clearly for unavailable accelerators."""
    if requested == "auto":
        if torch.cuda.is_available():
            return torch.device("cuda")
        mps = getattr(torch.backends, "mps", None)
        if mps is not None and mps.is_available():
            return torch.device("mps")
        return torch.device("cpu")

    if requested == "cuda" and not torch.cuda.is_available():
        raise RuntimeError("Device cuda diminta, tetapi CUDA tidak tersedia.")

    if requested == "mps":
        mps = getattr(torch.backends, "mps", None)
        if mps is None or not mps.is_available():
            raise RuntimeError("Device mps diminta, tetapi Apple Metal tidak tersedia.")

    return torch.device(requested)


def resolve_checkpoint(explicit: str | None, models_root: str | None) -> Path:
    """Find the checkpoint without downloading anything at runtime."""
    if explicit:
        checkpoint = Path(explicit).expanduser().resolve()
        if not checkpoint.is_file():
            raise FileNotFoundError(f"Checkpoint model tidak ditemukan: {checkpoint}")
        return checkpoint

    roots: list[Path] = []
    if models_root:
        roots.append(Path(models_root).expanduser())

    for variable in ("USEE_MODELS_ROOT", "FOODCOURT_MODELS_ROOT"):
        value = os.getenv(variable)
        if value:
            candidate = Path(value).expanduser()
            if candidate not in roots:
                roots.append(candidate)

    local_root = Path(__file__).resolve().parents[1] / "models"
    if local_root not in roots:
        roots.append(local_root)

    for root in roots:
        checkpoint = root / MODEL_FILENAME
        if checkpoint.is_file():
            return checkpoint

    searched = ", ".join(str(root / MODEL_FILENAME) for root in roots)
    raise FileNotFoundError(
        "Checkpoint DeepLabV3 tidak ditemukan. Lokasi yang dicek: " + searched
    )


class PersonPixelator:
    """Load DeepLabV3 and produce a person-redacted frame batch."""

    def __init__(
        self,
        checkpoint: Path,
        device: torch.device,
        person_threshold: float,
        block_ratio: float,
        min_block_px: int,
        boundary_ratio: float,
    ) -> None:
        weights = DeepLabV3_MobileNet_V3_Large_Weights.DEFAULT
        self.person_class = weights.meta["categories"].index("person")
        self.transform = weights.transforms()
        self.device = device
        self.person_threshold = person_threshold
        self.block_ratio = block_ratio
        self.min_block_px = min_block_px
        self.boundary_ratio = boundary_ratio

        self.model = deeplabv3_mobilenet_v3_large(
            weights=None,
            weights_backbone=None,
            num_classes=21,
            aux_loss=True,
        )
        state_dict = torch.load(
            checkpoint,
            map_location="cpu",
            weights_only=True,
        )
        self.model.load_state_dict(state_dict)
        self.model.eval().to(self.device)

    @torch.inference_mode()
    def redact_batch(self, frames: list[np.ndarray]) -> list[np.ndarray]:
        """Redact each input frame and return outputs in the same order."""
        outputs: list[np.ndarray | None] = [None] * len(frames)
        groups: dict[tuple[int, ...], list[tuple[int, torch.Tensor]]] = {}

        for index, frame in enumerate(frames):
            rgb = Image.fromarray(cv2.cvtColor(frame, cv2.COLOR_BGR2RGB))
            tensor = self.transform(rgb)
            groups.setdefault(tuple(tensor.shape), []).append((index, tensor))

        for items in groups.values():
            batch = torch.stack([tensor for _, tensor in items]).to(self.device)
            probabilities = self.model(batch)["out"].softmax(dim=1)
            masks = (
                (probabilities.argmax(1) == self.person_class)
                | (probabilities[:, self.person_class] >= self.person_threshold)
            ).cpu().numpy()

            for (index, _), mask in zip(items, masks):
                outputs[index] = paint_person_mask(
                    frames[index],
                    mask,
                    block_ratio=self.block_ratio,
                    min_block_px=self.min_block_px,
                    boundary_ratio=self.boundary_ratio,
                )

        if any(output is None for output in outputs):
            raise RuntimeError("Model tidak menghasilkan output untuk semua frame.")
        return [output for output in outputs if output is not None]


def make_temp_path(directory: Path, prefix: str, suffix: str) -> Path:
    """Reserve a unique path, then close it so OpenCV/ffmpeg can open it."""
    descriptor, name = tempfile.mkstemp(
        prefix=prefix,
        suffix=suffix,
        dir=directory,
    )
    os.close(descriptor)
    path = Path(name)
    path.unlink(missing_ok=True)
    return path


def mux_audio(
    silent_video: Path,
    input_video: Path,
    output_video: Path,
) -> bool:
    """Mux the original audio into the processed video when ffmpeg is present."""
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg is None:
        print("[warning] ffmpeg tidak ditemukan, output tidak memiliki audio.", flush=True)
        return False

    muxed_video = make_temp_path(output_video.parent, ".pixelated-mux-", ".mp4")
    command = [
        ffmpeg,
        "-y",
        "-loglevel",
        "error",
        "-i",
        str(silent_video),
        "-i",
        str(input_video),
        "-map",
        "0:v:0",
        "-map",
        "1:a?",
        "-c:v",
        "copy",
        "-c:a",
        "aac",
        "-shortest",
        "-movflags",
        "+faststart",
        str(muxed_video),
    ]
    try:
        result = subprocess.run(command, capture_output=True, text=True, check=False)
        if result.returncode != 0:
            detail = result.stderr.strip()[-1000:]
            print(
                "[warning] audio gagal dipertahankan, output tanpa audio."
                + (f" Detail: {detail}" if detail else ""),
                flush=True,
            )
            return False
        os.replace(muxed_video, output_video)
        return True
    finally:
        muxed_video.unlink(missing_ok=True)


def process_video(args: argparse.Namespace) -> Path:
    input_video = args.input.resolve()
    output_video = args.output.resolve()

    if input_video == output_video:
        raise ValueError("File output harus berbeda dari file input.")
    if not input_video.is_file():
        raise FileNotFoundError(f"Video input tidak ditemukan: {input_video}")
    if output_video.exists() and not args.force:
        raise FileExistsError(
            f"File output sudah ada: {output_video}. Gunakan --force untuk mengganti."
        )

    output_video.parent.mkdir(parents=True, exist_ok=True)
    checkpoint = resolve_checkpoint(args.model, args.models_root)
    device = resolve_device(args.device)

    print(f"[model] checkpoint={checkpoint}", flush=True)
    print(f"[model] device={device}", flush=True)
    pixelator = PersonPixelator(
        checkpoint=checkpoint,
        device=device,
        person_threshold=args.person_threshold,
        block_ratio=args.block_ratio,
        min_block_px=args.min_block_px,
        boundary_ratio=args.boundary_ratio,
    )

    capture = cv2.VideoCapture(str(input_video))
    if not capture.isOpened():
        raise RuntimeError(f"Video input tidak dapat dibuka: {input_video}")

    fps = float(capture.get(cv2.CAP_PROP_FPS))
    if not math.isfinite(fps) or fps <= 0:
        fps = DEFAULT_FPS
        print(f"[video] FPS tidak terbaca, memakai fallback {fps:g}", flush=True)

    total_frames = int(capture.get(cv2.CAP_PROP_FRAME_COUNT))
    first_ok, first_frame = capture.read()
    if not first_ok or first_frame is None:
        capture.release()
        raise RuntimeError(f"Video input tidak memiliki frame yang dapat dibaca: {input_video}")

    height, width = first_frame.shape[:2]
    aspect_ratio = width / height
    print(
        f"[video] input_size={width}x{height} aspect_ratio={aspect_ratio:.6f} "
        f"fps={fps:.3f}",
        flush=True,
    )
    silent_video = make_temp_path(output_video.parent, ".pixelated-video-", ".mp4")
    writer = cv2.VideoWriter(
        str(silent_video),
        cv2.VideoWriter_fourcc(*"mp4v"),
        fps,
        (width, height),
    )
    if not writer.isOpened():
        capture.release()
        silent_video.unlink(missing_ok=True)
        raise RuntimeError("Encoder video mp4v tidak tersedia di OpenCV.")
    output_size = (width, height)

    started = time.perf_counter()
    processed = 0
    pending: list[np.ndarray] = []

    def flush_pending() -> None:
        nonlocal processed
        if not pending:
            return
        redacted_frames = pixelator.redact_batch(pending)
        for redacted in redacted_frames:
            if redacted.shape[1::-1] != output_size:
                raise RuntimeError(
                    "Ukuran frame berubah saat masking, output dibatalkan "
                    "agar rasio video tetap sama."
                )
            writer.write(redacted)
            processed += 1
        pending.clear()
        if processed and processed % 100 == 0:
            if total_frames > 0:
                progress = f"{processed}/{total_frames} ({processed / total_frames:.0%})"
            else:
                progress = str(processed)
            print(f"[video] frame={progress}", flush=True)

    try:
        try:
            frame = first_frame
            while True:
                if args.max_frames is not None and processed >= args.max_frames:
                    break

                pending.append(frame)
                reaches_batch_limit = len(pending) >= args.batch_size
                reaches_frame_limit = (
                    args.max_frames is not None
                    and processed + len(pending) >= args.max_frames
                )
                if reaches_batch_limit or reaches_frame_limit:
                    if args.max_frames is not None:
                        pending[:] = pending[: args.max_frames - processed]
                    flush_pending()
                    if args.max_frames is not None and processed >= args.max_frames:
                        break

                ok, frame = capture.read()
                if not ok:
                    flush_pending()
                    break
        finally:
            capture.release()
            writer.release()
    except Exception:
        silent_video.unlink(missing_ok=True)
        raise

    if processed == 0:
        silent_video.unlink(missing_ok=True)
        raise RuntimeError("Tidak ada frame yang berhasil diproses.")

    if args.keep_audio and mux_audio(silent_video, input_video, output_video):
        silent_video.unlink(missing_ok=True)
    else:
        os.replace(silent_video, output_video)

    elapsed = time.perf_counter() - started
    print(
        f"[done] output={output_video} frames={processed} "
        f"elapsed={elapsed:.1f}s throughput={processed / max(elapsed, 1e-6):.2f} fps",
        flush=True,
    )
    return output_video


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Pixelate person pixels in a video with DeepLabV3-MobileNetV3-Large.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("input", type=Path, help="Path video input")
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        help="Path video output, default: <input>_pixelated.mp4",
    )
    parser.add_argument(
        "--model",
        help=f"Path checkpoint .pth, default: {MODEL_FILENAME} in the local models directory",
    )
    parser.add_argument(
        "--models-root",
        help="Folder containing the checkpoint, before environment and local fallback",
    )
    parser.add_argument(
        "--device",
        choices=("auto", "cpu", "cuda", "mps"),
        default="auto",
        help="Inference device",
    )
    parser.add_argument(
        "--batch-size",
        type=int,
        default=DEFAULT_BATCH_SIZE,
        help="Number of frames per inference batch",
    )
    parser.add_argument(
        "--person-threshold",
        type=float,
        default=DEFAULT_PERSON_THRESHOLD,
        help="Minimum person probability included in the mask",
    )
    parser.add_argument(
        "--block-ratio",
        type=float,
        default=DEFAULT_BLOCK_RATIO,
        help="Mosaic block size relative to the shorter frame side",
    )
    parser.add_argument(
        "--min-block-px",
        type=int,
        default=DEFAULT_MIN_BLOCK_PX,
        help="Minimum mosaic block size in pixels",
    )
    parser.add_argument(
        "--boundary-ratio",
        type=float,
        default=DEFAULT_BOUNDARY_RATIO,
        help="Boundary expansion relative to the shorter frame side",
    )
    parser.add_argument(
        "--max-frames",
        type=int,
        help="Optional frame limit for a short test run",
    )
    parser.add_argument(
        "--keep-audio",
        action=argparse.BooleanOptionalAction,
        default=True,
        help="Mux the original audio when ffmpeg is available",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Replace an existing output file",
    )
    return parser


def validate_args(args: argparse.Namespace) -> None:
    if args.batch_size < 1:
        raise ValueError("--batch-size harus minimal 1.")
    if args.person_threshold < 0 or args.person_threshold > 1:
        raise ValueError("--person-threshold harus berada di antara 0 dan 1.")
    if args.block_ratio <= 0:
        raise ValueError("--block-ratio harus lebih besar dari 0.")
    if args.min_block_px < 1:
        raise ValueError("--min-block-px harus minimal 1.")
    if args.boundary_ratio < 0:
        raise ValueError("--boundary-ratio tidak boleh negatif.")
    if args.max_frames is not None and args.max_frames < 1:
        raise ValueError("--max-frames harus minimal 1.")


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    if args.output is None:
        args.output = args.input.with_name(args.input.stem + "_pixelated.mp4")

    try:
        validate_args(args)
        process_video(args)
    except (FileExistsError, FileNotFoundError, RuntimeError, ValueError) as error:
        print(f"[error] {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("\n[error] Pemrosesan dihentikan.", file=sys.stderr)
        return 130
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
