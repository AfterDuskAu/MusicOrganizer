"""`musicorg status`: what the engine knows about the library.

The library in use, its environment warnings (step 03a), sources and item counts by
state with how many parses have low confidence (step 05), and the queue's state and
counts (step 09a). Needs no lock: the index and the queue are opened read-only.
"""

from __future__ import annotations

import os
from pathlib import Path
from typing import Any

from musicorg import __version__, library, normalize, queue, state
from musicorg.errors import MusicOrgError
from musicorg.index import Index
from musicorg.naming import LibraryPaths, is_junk


def set_aside(paths: LibraryPaths) -> dict[str, int]:
    """How many files are in `_Replaced/`, and their bytes (the app's Settings, 2026-12-25). It's
    only looked at: nothing clears it (rule 4). One that can't be looked at isn't counted."""
    files = size = 0
    for folder, _, names in os.walk(paths.replaced):
        for name in names:
            if is_junk(name):
                continue
            try:
                size += (Path(folder) / name).lstat().st_size
            except OSError:
                continue
            files += 1
    return {"files": files, "bytes": size}


def get_status(root: Path | None, *, brief: bool = False, warnings: bool = True) -> dict[str, Any]:
    """`brief` (2026-12-23, the app's `library.status`): only what the app is given, with
    how many tracks are only copies (`only_copy`), and not the sources or the parses of low
    confidence, which it isn't (they read state.json and every item). Without `warnings`
    there are none, and nothing is looked for: macOS is asked about the Time Machine disk
    by running a program of its own, and the disk how much room it has."""
    exists = root is not None and root.is_dir()
    is_library = root is not None and exists and library.is_library(root)
    result: dict[str, Any] = {
        "engine_version": __version__,
        "library": str(root) if root is not None else None,
        "library_exists": exists,
        "is_library": is_library,
        "sources": 0,
        "items": 0,
        "items_by_state": {},
        "low_confidence": 0,
        "tracks": 0,
        "queue": None,
        "warnings": library.environment_warnings(root)
        if warnings and root is not None and is_library
        else [],
    }
    if root is None or not is_library:
        return result
    paths = LibraryPaths(library.root_path(root))
    try:
        if not brief:
            result["sources"] = len(state.sources(state.State.load(paths.state_file).data))
        with Index(paths, write=False) as index:
            counts = index.counts_by_state()
            result["items_by_state"] = counts
            result["items"] = sum(counts.values())
            if brief:
                result["only_copy"] = index.only_copy_count()
            else:
                result["low_confidence"] = index.low_confidence_count(normalize.LOW_CONFIDENCE)
            result["tracks"] = index.library_track_count()
        result["queue"] = queue.status(paths)
    except MusicOrgError as exc:
        if warnings:
            result["warnings"].append(exc.message)
    return result
