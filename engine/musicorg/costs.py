"""What running the engine costs this computer: one line a day in its log (2026-12-23).

A memory leak, an index of 737 MB and a megabyte written at every sync had each been going on
for some time before anybody looked. So the engine counts a few things as it goes (`count`),
and once a day (and as it stops, after an hour or more) says them in one line: memory,
processor time, syncs, what was written of the watching, questions asked of plugins, the
index's size, and whether libtorrent is running. A warning when the app's memory or the index
is over its limit, so whoever looks at the log next starts from there.

Only numbers: no name, title or address is ever counted by. Nothing of it leaves this
computer, and it's in the log and nowhere else.
"""

from __future__ import annotations

import logging
import sys
import threading
import time
from collections import Counter
from pathlib import Path

log = logging.getLogger(__name__)

DAY_S = 24 * 3600.0
STOPPING_S = 3600.0  # as the engine stops, only after it has run this long since the last line
APP_MOST = 1_000_000_000  # bytes of memory; over it the line is a warning
INDEX_MOST = 200_000_000  # bytes on the disk; the same

# What's counted (`count`).
SYNCS = "syncs"  # a paired device asked for the list, or for its profile's watching
NOTHING_NEW = "nothing new"  # of those, the ones told it has it already (304)
WRITES, WRITTEN = "writes", "written"  # times watching.json was written, and bytes in all
QUESTIONS = "questions"  # asked of plugins

_counts: Counter[str] = Counter()
_lock = threading.Lock()


def count(what: str, by: int = 1) -> None:
    with _lock:
        _counts[what] += by


def taken() -> Counter[str]:
    """What's been counted since the last time it was taken."""
    with _lock:
        said = _counts.copy()
        _counts.clear()
    return said


def highest_memory() -> int | None:
    """The most memory the engine has had since it started, in bytes. None on Windows."""
    if sys.platform == "win32":
        return None
    import resource

    most = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
    return int(most) if sys.platform == "darwin" else int(most) * 1024  # (Linux says it in KB)


class Day:
    """The time since the last line, and the line."""

    def __init__(self) -> None:
        self._began = time.time()
        self._processor = time.process_time()

    def so_far(self) -> float:
        return max(0.0, time.time() - self._began)

    def say(
        self, *, app: int | None, engine: int | None, index: Path | None, film_engine: bool
    ) -> None:
        """`app` and `engine`: their memory now, in bytes, or None when it isn't known."""
        hours = self.so_far() / 3600
        processor = time.process_time()
        used, self._processor, self._began = processor - self._processor, processor, time.time()
        counted, most = taken(), highest_memory()
        try:
            size = index.stat().st_size if index is not None else None
        except OSError:
            size = None
        over = [
            what
            for what, now, limit in (
                ("the app's memory", app, APP_MOST), ("the index", size, INDEX_MOST),
            )
            if now is not None and now > limit
        ]  # fmt: skip
        log.log(
            logging.WARNING if over else logging.INFO,
            "costs: in %.0f h: memory: the app %s, the engine %s (%s at most); processor %.0f s; "
            "%d syncs (%d with nothing new to give); watching written %d times (%s); "
            "%d questions to plugins; the index %s; the film engine %s%s",
            hours, _mb(app), _mb(engine), _mb(most), used,
            counted[SYNCS], counted[NOTHING_NEW], counted[WRITES], _mb(counted[WRITTEN]),
            counted[QUESTIONS], _mb(size), "running" if film_engine else "resting",
            f". Over its limit: {' and '.join(over)}" if over else "",
        )  # fmt: skip


def _mb(size: int | None) -> str:
    return "not known" if size is None else f"{size / 1e6:.1f} MB"
