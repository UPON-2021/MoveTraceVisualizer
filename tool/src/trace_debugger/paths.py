from __future__ import annotations

from pathlib import Path
from typing import Iterable


def list_all_traces(traces_dir: Path) -> list[Path]:
    return sorted(
        path
        for path in traces_dir.iterdir()
        if path.is_file() and path.name.endswith((".json", ".json.zst", ".ndjson", ".ndjson.zst"))
    )


def resolve_trace_paths(traces_dir: Path, pattern: str) -> Iterable[Path]:
    return sorted(path for path in traces_dir.glob(pattern) if path.is_file())


def resolve_trace_path(raw: str | None, traces_dir: Path) -> Path:
    if raw is None:
        raise SystemExit("trace path is required")
    candidate = Path(raw)
    if candidate.exists():
        return candidate
    candidate = traces_dir / raw
    if candidate.exists():
        return candidate
    raise SystemExit(f"trace not found: {raw}")

