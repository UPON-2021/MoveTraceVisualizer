from __future__ import annotations

from contextlib import contextmanager
from pathlib import Path
import subprocess
from typing import Iterator, TextIO


@contextmanager
def open_trace_text(path: Path) -> Iterator[TextIO]:
    if path.suffix == ".zst":
        try:
            process = subprocess.Popen(
                ["zstd", "-dc", str(path)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
        except FileNotFoundError as exc:
            raise RuntimeError("zstd is required to read .zst trace files") from exc
        assert process.stdout is not None
        try:
            yield process.stdout
        finally:
            process.stdout.close()
            stderr = process.stderr.read() if process.stderr is not None else ""
            return_code = process.wait()
            if return_code not in (0, -13):
                raise RuntimeError(
                    f"failed to decompress {path} with zstd (exit {return_code}): {stderr.strip()}"
                )
        return

    with path.open("r", encoding="utf-8") as handle:
        yield handle
