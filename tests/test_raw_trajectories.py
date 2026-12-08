import csv

import pandas as pd

from pipeline.run import _write_trajectories


def test_trajectory_exports_keep_all_samples_and_identity_quality(tmp_path):
    tracks = {7: [(0.0, 1.2, 3.4), (0.2, 1.3, 3.5)], 12: [(0.4, 8.0, 2.0)]}
    quality = {7: {"score": 0.9, "level": "high"}}

    parquet_uri, csv_uri = _write_trajectories(tracks, quality, tmp_path)

    assert parquet_uri == (tmp_path / "trajectories.parquet").as_uri()
    assert csv_uri == (tmp_path / "trajectories.csv").as_uri()
    parquet = pd.read_parquet(tmp_path / "trajectories.parquet")
    text = pd.read_csv(tmp_path / "trajectories.csv")
    pd.testing.assert_frame_equal(text, parquet)
    assert text["id"].tolist() == [7, 7, 12]
    assert text["identityLevel"].tolist() == ["high", "high", "singleCamera"]


def test_csv_survives_parquet_writer_failure(tmp_path, monkeypatch):
    def unavailable(*args, **kwargs):
        raise ImportError("Parquet support unavailable")

    monkeypatch.setattr(pd.DataFrame, "to_parquet", unavailable)
    parquet_uri, csv_uri = _write_trajectories({}, {}, tmp_path)

    assert parquet_uri is None
    assert csv_uri == (tmp_path / "trajectories.csv").as_uri()
    with (tmp_path / "trajectories.csv").open(newline="") as stream:
        assert list(csv.reader(stream)) == [["t", "id", "x", "y", "identityScore", "identityLevel"]]


def test_parquet_survives_csv_writer_failure(tmp_path, monkeypatch):
    def unavailable(*args, **kwargs):
        raise OSError("CSV write unavailable")

    monkeypatch.setattr(csv, "writer", unavailable)
    parquet_uri, csv_uri = _write_trajectories({7: [(0.0, 1.2, 3.4)]}, {}, tmp_path)

    assert csv_uri is None
    assert parquet_uri == (tmp_path / "trajectories.parquet").as_uri()
    assert pd.read_parquet(tmp_path / "trajectories.parquet")["id"].tolist() == [7]
