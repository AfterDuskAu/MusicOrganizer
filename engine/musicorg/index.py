"""The library's SQLite databases (docs/LIBRARY_CONTRACT.md section 5).

- `.musicorg/index.sqlite`: a cache of what scans found. Everything in it can be rebuilt
  from the files and state.json (`musicorg index rebuild`).
- `.musicorg/queue.sqlite`: the job queue (step 09a). Not a cache: never deleted.

Under rule 3 of CLAUDE.md this module owns both files. Write opens (commands holding the
library's lock) use WAL mode, so read-only opens (commands without the lock) can read
while a writer works. Each thread gets its own connection.
"""

from __future__ import annotations

import hashlib
import json
import logging
import os
import shutil
import sqlite3
import tempfile
import threading
import unicodedata
import zlib
from collections.abc import Callable, Iterable, Iterator, Sequence
from contextlib import contextmanager
from datetime import UTC, datetime, timedelta
from pathlib import Path
from types import TracebackType
from typing import Any

from musicorg.errors import LibraryIndexError
from musicorg.naming import LibraryPaths

log = logging.getLogger(__name__)

# 2: library_tracks.details_json, for the app's library list (v0.2)
# 3: library_tracks.match (MUSICORG_MATCH), so an `unconfirmed` copy can be told apart
# (2026-12-23: search_cache.response_z, an answer kept compressed, added without a new
# version: an engine from before reads such a row as nothing kept, and asks again.)
SCHEMA_VERSION = 3

# Answers kept in the search cache that are kept for good (the owner: "kept for good"): a
# song's lyrics timed to its video, or by what's heard in it, which can cost a download to
# work out again. Never pruned, and kept through `index rebuild` (2026-12-23).
KEPT_FOR_GOOD = ("video lyrics ", "heard ")
# The longest any other answer in the search cache is believed (`cached_search`'s
# `max_age_days`, whoever asks): one older is pruned.
PRUNE_AFTER_DAYS = 30

_TABLES = """
CREATE TABLE sources (
    id TEXT PRIMARY KEY,
    path TEXT NOT NULL,
    added_at TEXT NOT NULL,
    scanned_at TEXT
);
CREATE TABLE external_items (
    id TEXT PRIMARY KEY,
    source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
    rel_path TEXT NOT NULL,
    size INTEGER NOT NULL,
    mtime_ns INTEGER NOT NULL,
    sha1_head TEXT,
    ext TEXT NOT NULL,
    codec TEXT,
    duration_s REAL,
    bitrate_kbps INTEGER,
    raw_tags_json TEXT NOT NULL DEFAULT '{}',
    parsed_artist TEXT,
    parsed_title TEXT,
    parsed_version_json TEXT NOT NULL DEFAULT '[]',
    parse_confidence REAL NOT NULL DEFAULT 0,
    parsed_json TEXT NOT NULL DEFAULT '{}',
    flags_json TEXT NOT NULL DEFAULT '[]',
    state TEXT NOT NULL DEFAULT 'new',
    reasons_json TEXT NOT NULL DEFAULT '[]',
    scanned_at TEXT NOT NULL,
    UNIQUE (source_id, rel_path)
);
CREATE INDEX external_items_state ON external_items (state);
CREATE TABLE library_tracks (
    rel_path TEXT PRIMARY KEY,
    musicorg_id TEXT,
    size INTEGER NOT NULL,
    mtime_ns INTEGER NOT NULL,
    title TEXT,
    artist TEXT,
    album TEXT,
    duration_s REAL,
    source TEXT,
    source_id TEXT,
    only_copy INTEGER NOT NULL DEFAULT 0,
    origin_path TEXT,
    details_json TEXT,
    match TEXT
);
CREATE INDEX library_tracks_id ON library_tracks (musicorg_id);
CREATE INDEX library_tracks_origin ON library_tracks (origin_path);
CREATE TABLE search_cache (
    query_key TEXT PRIMARY KEY,
    fetched_at TEXT NOT NULL,
    response_json TEXT NOT NULL,
    response_z BLOB
);
CREATE TABLE candidates (
    id TEXT PRIMARY KEY,
    item_id TEXT NOT NULL REFERENCES external_items(id) ON DELETE CASCADE,
    video_id TEXT NOT NULL,
    payload_json TEXT NOT NULL,
    score REAL NOT NULL,
    reasons_json TEXT NOT NULL DEFAULT '[]'
);
CREATE INDEX candidates_item ON candidates (item_id);
CREATE TABLE fingerprints (
    path TEXT PRIMARY KEY,
    size INTEGER NOT NULL,
    mtime_ns INTEGER NOT NULL,
    duration_s REAL,
    fp_blob BLOB
);
"""
_TABLE_NAMES = (
    "candidates", "external_items", "sources", "library_tracks", "search_cache", "fingerprints",
)  # fmt: skip
_JSON_COLUMNS = ("raw_tags_json", "parsed_version_json", "parsed_json", "flags_json",
                 "reasons_json")  # fmt: skip

# The mark on a link the owner pasted in review that scored too low to be accepted
# (review reason `url_low_score`): `"pasted": true` in that stored candidate's payload.
# `candidates()` and `all_candidates()` give the marked candidate out first, whatever its
# score, so it's candidate 1 wherever the item's candidates are shown and the owner can
# accept it. Only `review` puts the mark on and takes it off. The matcher leaves an item
# alone while its marked link waits for the owner's answer (`match.link_waiting`), and the
# rows it stores for any other item are made afresh and never carry a mark. A rebuild
# empties the candidates, the mark with them.
# It lives in the payload, not in a column of its own, so the index's version is the same.
PASTED = "pasted"


def item_id(source_id: str, rel_path: str) -> str:
    """An external item's stable id: `i_` + 16 hex characters of SHA-1 of
    `<source_id>/<rel_path>` (NFC, `/` separators). It survives a rebuild, so decisions
    in state.json reattach to the same file."""
    key = unicodedata.normalize("NFC", f"{source_id}/{rel_path}")
    return "i_" + hashlib.sha1(key.encode("utf-8"), usedforsecurity=False).hexdigest()[:16]


class Index:
    """index.sqlite. `write=False` opens it read-only; a missing file then reads as empty."""

    def __init__(self, paths: LibraryPaths, *, write: bool) -> None:
        self.paths = paths
        self.path = paths.index_file
        self.write = write
        self._local = threading.local()
        self._connections: list[sqlite3.Connection] = []
        self._lock = threading.Lock()
        if write:
            try:
                self._prepare()
            except BaseException:
                self.close()  # on Windows a file still open can't be set aside (2026-12-23)
                raise

    # ---- connections -------------------------------------------------------------------

    @property
    def conn(self) -> sqlite3.Connection | None:
        """This thread's connection; None for a read-only open of a missing index. Anything
        that wants the index while it's being tidied (`vacuum`, on another thread) stops
        the tidying at once."""
        tidier = _TIDIER[0]
        if tidier is not None and tidier != threading.get_ident():
            _WANTED.set()
        conn = getattr(self._local, "conn", None)
        if conn is None:
            conn = self._connect()
            self._local.conn = conn
        return conn

    def _connect(self) -> sqlite3.Connection | None:
        try:
            if self.write:
                conn = sqlite3.connect(self.path, timeout=30, check_same_thread=True)
            else:
                if not self.path.exists():
                    return None
                uri = f"{self.path.as_uri()}?mode=ro"
                conn = sqlite3.connect(uri, uri=True, timeout=30, check_same_thread=True)
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA foreign_keys = ON")
        except sqlite3.Error as exc:
            raise _damaged(self.path, exc) from exc
        with self._lock:
            self._connections.append(conn)
        return conn

    def _prepare(self) -> None:
        conn = self.conn
        assert conn is not None
        try:
            conn.execute("PRAGMA journal_mode = WAL")
            conn.execute("PRAGMA synchronous = NORMAL")
            version = conn.execute("PRAGMA user_version").fetchone()[0]
            if version == 0 and not self._tables():
                with conn:
                    conn.executescript(_TABLES)
                    conn.execute(f"PRAGMA user_version = {SCHEMA_VERSION}")
                return
            if version in (1, 2):  # versions 2 and 3 only added a column: no rebuild needed
                with conn:
                    if version == 1:
                        conn.execute("ALTER TABLE library_tracks ADD COLUMN details_json TEXT")
                    conn.execute("ALTER TABLE library_tracks ADD COLUMN match TEXT")
                    conn.execute(f"PRAGMA user_version = {SCHEMA_VERSION}")
                version = SCHEMA_VERSION
        except sqlite3.DatabaseError as exc:
            raise _damaged(self.path, exc) from exc
        self._check_version(version)
        try:
            self._add_packed_answers()
        except sqlite3.DatabaseError as exc:
            raise _damaged(self.path, exc) from exc

    def _add_packed_answers(self) -> None:
        """search_cache's `response_z` (2026-12-23): added to an index made before it, or
        by an engine from before it (whose rebuild makes the table without it)."""
        conn = self.conn
        assert conn is not None
        columns = self._search_cache_columns()
        if not columns or "response_z" in columns:
            return
        # Looked at again once no other engine can be adding it too (2026-12-23: two opens at
        # once both added it, and the second was told the index was damaged).
        conn.execute("BEGIN IMMEDIATE")
        try:
            if "response_z" not in self._search_cache_columns():
                conn.execute("ALTER TABLE search_cache ADD COLUMN response_z BLOB")
            conn.commit()
        except BaseException:
            conn.rollback()
            raise

    def _search_cache_columns(self) -> set[str]:
        conn = self.conn
        assert conn is not None
        return {row[1] for row in conn.execute("PRAGMA table_info(search_cache)")}

    def _tables(self) -> list[str]:
        conn = self.conn
        assert conn is not None
        rows = conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'").fetchall()
        return [row[0] for row in rows]

    def _check_version(self, version: int) -> None:
        if version > SCHEMA_VERSION:
            raise LibraryIndexError(
                f"The library's index ({self.path}) was made by a newer version of Bear "
                "Media. Update the engine, or run `musicorg index rebuild`."
            )
        if version < SCHEMA_VERSION:
            raise LibraryIndexError(
                f"The library's index ({self.path}) is from an older version. Run "
                "`musicorg index rebuild` to bring it up to date."
            )

    def close(self) -> None:
        with self._lock:
            connections, self._connections = self._connections, []
        for conn in connections:
            conn.close()
        self._local = threading.local()

    def __enter__(self) -> Index:
        return self

    def __exit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        tb: TracebackType | None,
    ) -> None:
        self.close()

    @contextmanager
    def transaction(self) -> Iterator[sqlite3.Connection]:
        conn = self._writable()
        with conn:
            yield conn

    @contextmanager
    def _writing_songs(self) -> Iterator[sqlite3.Connection]:
        """A transaction that changes the library's songs, counted for `songs_stamp`: once
        it's over, however it ends."""
        try:
            with self.transaction() as conn:
                yield conn
        finally:
            self._songs_written()

    def _songs_written(self) -> None:
        with _SONGS_LOCK:
            _SONGS_WRITTEN[self.path] = _SONGS_WRITTEN.get(self.path, 0) + 1

    def songs_stamp(self) -> int:
        """Tells one state of the library's songs in this index from another, without
        reading them (2026-12-23): it goes up each time this process writes them, and only
        the process that holds the library's lock does. Asked for before the songs are read,
        so what's made of them is never taken as newer than it is."""
        with _SONGS_LOCK:
            return _SONGS_WRITTEN.get(self.path, 0)

    def _writable(self) -> sqlite3.Connection:
        if not self.write:
            raise RuntimeError("the index was opened read-only")
        conn = self.conn
        assert conn is not None
        return conn

    def _rows(self, sql: str, params: Iterable[Any] = ()) -> list[sqlite3.Row]:
        conn = self.conn
        if conn is None:
            return []
        try:
            return conn.execute(sql, tuple(params)).fetchall()
        except sqlite3.OperationalError as exc:
            if "no such table" in str(exc):
                return []  # a read-only open of an index that was never set up
            raise _damaged(self.path, exc) from exc
        except sqlite3.DatabaseError as exc:
            raise _damaged(self.path, exc) from exc

    # ---- rebuilding --------------------------------------------------------------------

    def reset(
        self,
        *,
        library_tracks: Iterable[dict[str, Any]] = (),
        kept: Iterable[dict[str, Any]] = (),
    ) -> None:
        """Empty the index and recreate its tables (the start of a rebuild), with
        `library_tracks`, and the rows it had that are `kept` as they were (2026-12-24), put in in
        the same transaction (2026-12-23). Only index.sqlite is
        touched; queue.sqlite never is. The answers kept for good (`KEPT_FOR_GOOD`) are kept
        through it (2026-12-23).

        An index SQLite finds damaged as it's emptied (one that opens, but is damaged
        further in) is set aside beside it and made anew (2026-12-23: every rebuild failed
        on it the same way). Needs the library's lock, as a rebuild does."""
        songs = [list(library_tracks), list(kept)]  # apart: what's kept of each differs
        try:
            self._reset(songs)
        except sqlite3.DatabaseError as exc:
            if not _is_damage(exc):
                raise
            self.close()
            aside = _set_aside(self.path)
            log.warning("The index is damaged (%s): set aside as %s, and made again", exc,
                        aside.name)  # fmt: skip
            self._prepare()
            self._reset(songs)
        finally:
            self._songs_written()

    def _reset(self, songs: list[list[dict[str, Any]]]) -> None:
        conn = self._writable()
        conn.execute("PRAGMA foreign_keys = OFF")  # (it can't be changed within a transaction)
        try:
            # All of it in one transaction, so a crash or Ctrl-C part way leaves the index as
            # it was (2026-12-23: each DROP was its own, and what's kept for good was only in
            # memory until the end). `executescript` would commit first, so one at a time.
            conn.execute("BEGIN IMMEDIATE")
            try:
                kept = self._kept_for_good()
                for name in _TABLE_NAMES:
                    conn.execute(f"DROP TABLE IF EXISTS {name}")
                for statement in _statements(_TABLES):
                    conn.execute(statement)
                conn.execute(f"PRAGMA user_version = {SCHEMA_VERSION}")
                conn.executemany(
                    "INSERT INTO search_cache (query_key, fetched_at, response_json, response_z) "
                    "VALUES (?, ?, ?, ?)",
                    kept,
                )
                for rows in songs:
                    _put_library_tracks(conn, rows)
                conn.commit()
            except BaseException:
                conn.rollback()
                raise
        finally:
            conn.execute("PRAGMA foreign_keys = ON")
        conn.execute("VACUUM")

    def _kept_for_good(self) -> list[tuple[Any, Any, Any, Any]]:
        """The search cache's rows that are kept for good, as they are (none from an index
        that can't be read: a rebuild is for that too)."""
        try:
            rows = self._rows("SELECT * FROM search_cache WHERE " + _KEPT_FOR_GOOD_SQL)
        except LibraryIndexError:
            return []
        return [
            (row["query_key"], row["fetched_at"], row["response_json"],
             row["response_z"] if "response_z" in row.keys() else None)
            for row in rows
        ]  # fmt: skip

    # ---- sources -----------------------------------------------------------------------

    def put_source(self, source_id: str, path: str, added_at: str) -> None:
        with self.transaction() as conn:
            conn.execute(
                "INSERT INTO sources (id, path, added_at) VALUES (?, ?, ?) "
                "ON CONFLICT (id) DO UPDATE SET path = excluded.path",
                (source_id, path, added_at),
            )

    def remove_source(self, source_id: str) -> int:
        """Forget a source and its items. Returns how many items went."""
        with self.transaction() as conn:
            count = conn.execute(
                "SELECT COUNT(*) FROM external_items WHERE source_id = ?", (source_id,)
            ).fetchone()[0]
            conn.execute("DELETE FROM sources WHERE id = ?", (source_id,))
        return int(count)

    def mark_scanned(self, source_id: str, when: str) -> None:
        with self.transaction() as conn:
            conn.execute("UPDATE sources SET scanned_at = ? WHERE id = ?", (when, source_id))

    def sources(self) -> dict[str, dict[str, Any]]:
        rows = self._rows(
            "SELECT s.id, s.path, s.added_at, s.scanned_at, COUNT(i.id) AS items "
            "FROM sources s LEFT JOIN external_items i ON i.source_id = s.id "
            "GROUP BY s.id ORDER BY s.added_at"
        )
        return {row["id"]: dict(row) for row in rows}

    # ---- external items ----------------------------------------------------------------

    def known_files(self, source_id: str) -> dict[str, tuple[str, int, int]]:
        """rel_path → (item id, size, mtime_ns) for a source's items."""
        rows = self._rows(
            "SELECT id, rel_path, size, mtime_ns FROM external_items WHERE source_id = ?",
            (source_id,),
        )
        return {row["rel_path"]: (row["id"], row["size"], row["mtime_ns"]) for row in rows}

    def unreadable_files(self, source_id: str) -> set[str]:
        """The rel_paths of a source's items whose audio couldn't be read when last
        looked at (the scan's `unreadable` flag), to be read again (2026-12-24)."""
        rows = self._rows(
            "SELECT rel_path FROM external_items WHERE source_id = ? "
            "AND flags_json LIKE '%\"unreadable\"%'",
            (source_id,),
        )
        return {row["rel_path"] for row in rows}

    def put_items(self, items: Iterable[dict[str, Any]]) -> None:
        """Insert or replace items (dicts with the column names; JSON columns may be
        Python values). A replaced item loses its match candidates."""
        rows = [_to_row(item) for item in items]
        if not rows:
            return
        columns = list(rows[0])
        sql = (
            f"INSERT INTO external_items ({', '.join(columns)}) "
            f"VALUES ({', '.join('?' for _ in columns)}) "
            f"ON CONFLICT (id) DO UPDATE SET "
            + ", ".join(f"{c} = excluded.{c}" for c in columns if c != "id")
        )
        with self.transaction() as conn:
            conn.executemany(
                "DELETE FROM candidates WHERE item_id = ?", [(row["id"],) for row in rows]
            )
            conn.executemany(sql, [tuple(row[c] for c in columns) for row in rows])

    def delete_items(self, ids: Iterable[str]) -> int:
        batch = [(i,) for i in ids]
        if not batch:
            return 0
        with self.transaction() as conn:
            conn.executemany("DELETE FROM external_items WHERE id = ?", batch)
        return len(batch)

    def item(self, item_id: str) -> dict[str, Any] | None:
        rows = self._rows("SELECT * FROM external_items WHERE id = ?", (item_id,))
        return _from_row(rows[0]) if rows else None

    def items(self, *, source_id: str | None = None) -> list[dict[str, Any]]:
        if source_id is None:
            rows = self._rows("SELECT * FROM external_items ORDER BY source_id, rel_path")
        else:
            rows = self._rows(
                "SELECT * FROM external_items WHERE source_id = ? ORDER BY rel_path", (source_id,)
            )
        return [_from_row(row) for row in rows]

    def set_state(self, item_id: str, state: str, reasons: list[str] | None = None) -> None:
        with self.transaction() as conn:
            conn.execute(
                "UPDATE external_items SET state = ?, reasons_json = ? WHERE id = ?",
                (state, json.dumps(reasons or []), item_id),
            )

    def counts_by_state(self) -> dict[str, int]:
        rows = self._rows("SELECT state, COUNT(*) AS n FROM external_items GROUP BY state")
        return {row["state"]: row["n"] for row in sorted(rows, key=lambda r: r["state"])}

    def low_confidence_count(self, below: float) -> int:
        rows = self._rows(
            "SELECT COUNT(*) AS n FROM external_items WHERE parse_confidence < ?", (below,)
        )
        return int(rows[0]["n"]) if rows else 0

    def items_in_states(self, states: Iterable[str]) -> list[dict[str, Any]]:
        wanted = list(states)
        marks = ", ".join("?" for _ in wanted)
        rows = self._rows(
            f"SELECT * FROM external_items WHERE state IN ({marks}) ORDER BY source_id, rel_path",
            wanted,
        )
        return [_from_row(row) for row in rows]

    # ---- match candidates (step 06) -----------------------------------------------------

    def set_match(
        self, item_id: str, state: str, reasons: list[str], candidates: list[dict[str, Any]]
    ) -> None:
        """An item's match result: its state and reasons, and its candidates (each a dict
        with `id`, `video_id`, `score`, `reasons` and the `payload` to show), replacing any
        it had. One transaction, so an interrupted run never leaves half a result."""
        with self.transaction() as conn:
            conn.execute("DELETE FROM candidates WHERE item_id = ?", (item_id,))
            conn.executemany(
                "INSERT INTO candidates (id, item_id, video_id, payload_json, score, reasons_json) "
                "VALUES (?, ?, ?, ?, ?, ?)",
                [
                    (
                        c["id"],
                        item_id,
                        c["video_id"],
                        json.dumps(c["payload"], ensure_ascii=False),
                        c["score"],
                        json.dumps(c["reasons"], ensure_ascii=False),
                    )
                    for c in candidates
                ],
            )
            conn.execute(
                "UPDATE external_items SET state = ?, reasons_json = ? WHERE id = ?",
                (state, json.dumps(reasons, ensure_ascii=False), item_id),
            )

    def candidates(self, item_id: str) -> list[dict[str, Any]]:
        """An item's candidates, best first. A link the owner pasted that scored too low
        to be accepted (`PASTED`) comes before all of them."""
        rows = self._rows(
            "SELECT * FROM candidates WHERE item_id = ? ORDER BY score DESC, rowid", (item_id,)
        )
        return _pasted_first([_candidate(row) for row in rows])

    def all_candidates(self) -> dict[str, list[dict[str, Any]]]:
        """Every item's candidates, in the order `candidates()` gives them, by item id
        (one query for a report)."""
        rows = self._rows("SELECT * FROM candidates ORDER BY item_id, score DESC, rowid")
        found: dict[str, list[dict[str, Any]]] = {}
        for row in rows:
            found.setdefault(row["item_id"], []).append(_candidate(row))
        return {item_id: _pasted_first(options) for item_id, options in found.items()}

    # ---- search cache (step 06) ---------------------------------------------------------

    def cached_search(self, key: str, *, max_age_days: float) -> Any | None:
        """A raw search response saved under `key`, if it's younger than `max_age_days`."""
        rows = self._rows("SELECT * FROM search_cache WHERE query_key = ?", (key,))
        if not rows:
            return None
        try:
            fetched = datetime.fromisoformat(rows[0]["fetched_at"])
        except ValueError:
            return None
        if datetime.now(UTC) - fetched > timedelta(days=max_age_days):
            return None
        return _answer(rows[0])

    def search_keys(self, prefix: str) -> list[str]:
        """The keys beginning `prefix` that an answer is kept under."""
        rows = self._rows(
            "SELECT query_key FROM search_cache WHERE query_key >= ? AND query_key < ?",
            (prefix, prefix + "\U0010ffff"),
        )
        return [row["query_key"] for row in rows]

    def put_search(self, key: str, response: Any, *, packed: bool = False) -> None:
        """Keep a response under `key`. `packed` (2026-12-23): kept compressed, for a big
        answer that's often asked for again (LRCLIB's lyrics). An engine from before reads
        it as nothing kept, and asks again."""
        now = datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
        text = json.dumps(response, ensure_ascii=False)
        kept: tuple[str, bytes | None] = _packed(text) if packed else (text, None)
        with self.transaction() as conn:
            conn.execute(
                "INSERT OR REPLACE INTO search_cache (query_key, fetched_at, response_json, "
                "response_z) VALUES (?, ?, ?, ?)",
                (key, now, *kept),
            )

    # ---- tidying the search cache (2026-12-23) --------------------------------------------

    def repack(
        self, prefix: str, slim: Callable[[Any], Any], *, after: str = "", most: int = 25
    ) -> tuple[int, str | None]:
        """Keep up to `most` of the answers under keys beginning `prefix`, after the key
        `after`, as `slim` makes them and compressed, as `put_search(packed=True)` keeps
        them now; each keeps when it was fetched. Returns how many were, and the key to
        carry on after (None once there are no more). One that can't be read is let go.
        GaveWay, with nothing changed, when anything else wants the index meanwhile."""
        rows = self._rows(
            "SELECT query_key, fetched_at, response_json FROM search_cache "
            "WHERE query_key > ? AND query_key >= ? AND query_key < ? AND response_z IS NULL "
            "ORDER BY query_key LIMIT ?",
            (after, prefix, prefix + "\U0010ffff", most),
        )
        if not rows:
            return 0, None
        done = 0
        with self.transaction() as conn, _giving_way(conn):
            for row in rows:
                key, fetched = row["query_key"], row["fetched_at"]
                try:
                    text = json.dumps(slim(json.loads(row["response_json"])), ensure_ascii=False)
                except (ValueError, TypeError, RecursionError):
                    conn.execute("DELETE FROM search_cache WHERE query_key = ?", (key,))
                    continue
                conn.execute(
                    "UPDATE search_cache SET response_json = ?, response_z = ? "
                    "WHERE query_key = ? AND fetched_at = ? AND response_z IS NULL",
                    (*_packed(text), key, fetched),
                )
                done += 1
        return done, rows[-1]["query_key"]

    def expired_search(self) -> list[str]:
        """The keys of the answers older than any are believed (`PRUNE_AFTER_DAYS`), never
        one kept for good: found in one reading of the cache, which holds up nobody."""
        rows = self._rows(
            f"SELECT query_key FROM search_cache WHERE fetched_at < ? "
            f"AND NOT ({_KEPT_FOR_GOOD_SQL}) ORDER BY query_key",
            (_prune_before(),),
        )
        return [row["query_key"] for row in rows]

    def prune_search(self, keys: Sequence[str]) -> int:
        """Let go of these answers, each if it's still past its time (`expired_search`).
        Returns how many went. GaveWay, with nothing changed, when anything else wants the
        index meanwhile."""
        before, gone = _prune_before(), 0
        with self.transaction() as conn, _giving_way(conn):
            for key in keys:
                gone += conn.execute(
                    f"DELETE FROM search_cache WHERE query_key = ? AND fetched_at < ? "
                    f"AND NOT ({_KEPT_FOR_GOOD_SQL})",
                    (key, before),
                ).rowcount
        return gone

    def room_to_tidy(self) -> int | None:
        """How many bytes of the file a VACUUM would give back, when that's worth it (a
        fifth of the file and 64 MB at least) and there's room for it (what's kept, and
        1 GB besides, in the system's temporary folder, where SQLite makes the new copy,
        and again beside the index, where it's written back); else None."""
        conn = self._writable()
        page = conn.execute("PRAGMA page_size").fetchone()[0]
        pages = conn.execute("PRAGMA page_count").fetchone()[0]
        free = conn.execute("PRAGMA freelist_count").fetchone()[0]
        spare, kept = free * page, (pages - free) * page
        if spare < TIDY_LEAST_BYTES or spare < pages * page / 5:
            return None
        here, temporary = self.path.parent, Path(tempfile.gettempdir())
        need = kept + TIDY_ROOM_BYTES
        if os.stat(here).st_dev == os.stat(temporary).st_dev:
            need += kept
        elif shutil.disk_usage(temporary).free < need:
            return None
        if shutil.disk_usage(here).free < need:
            return None
        return int(spare)

    def write_back(self) -> None:
        """Write what's in the index's log back into its file, as much as can be without
        waiting for anyone (a PASSIVE checkpoint): readers and writers go on meanwhile."""
        conn = self.conn
        if conn is None or not self.write:
            return
        try:
            conn.execute("PRAGMA wal_checkpoint(PASSIVE)")
        except sqlite3.OperationalError:
            pass  # written back by itself later

    def vacuum(self) -> bool:
        """VACUUM the index: its file made as small as what's in it, each table's rows put
        together. Anything else that wants the index meanwhile, in this engine, stops it
        at once (`conn`), and nothing is lost: False then. Called on a thread of its own,
        never while a request or a job is working."""
        conn = self._writable()
        try:
            with _giving_way(conn):
                conn.execute("VACUUM")
        except GaveWay:
            return False
        except sqlite3.OperationalError as exc:
            raise _damaged(self.path, exc) from exc
        self.write_back()  # what it wrote, back in the file
        return True

    # ---- fingerprints (step 08) ---------------------------------------------------------

    def cached_fingerprint(
        self, path: str, size: int, mtime_ns: int
    ) -> tuple[float | None, bytes] | None:
        """A whole-file fingerprint saved for `path`, if the file hasn't changed since:
        (duration_s, the raw items as little-endian 32-bit words)."""
        rows = self._rows(
            "SELECT duration_s, fp_blob FROM fingerprints "
            "WHERE path = ? AND size = ? AND mtime_ns = ?",
            (path, size, mtime_ns),
        )
        if not rows or rows[0]["fp_blob"] is None:
            return None
        return rows[0]["duration_s"], bytes(rows[0]["fp_blob"])

    def put_fingerprint(
        self, path: str, size: int, mtime_ns: int, duration_s: float, blob: bytes
    ) -> None:
        with self.transaction() as conn:
            conn.execute(
                "INSERT OR REPLACE INTO fingerprints (path, size, mtime_ns, duration_s, fp_blob) "
                "VALUES (?, ?, ?, ?, ?)",
                (path, size, mtime_ns, duration_s, blob),
            )

    # ---- library tracks ----------------------------------------------------------------

    def put_library_tracks(self, tracks: Iterable[dict[str, Any]]) -> None:
        rows = list(tracks)
        if not rows:
            return
        with self._writing_songs() as conn:
            _put_library_tracks(conn, rows)

    def library_tracks(self) -> list[dict[str, Any]]:
        return [dict(row) for row in self._rows("SELECT * FROM library_tracks ORDER BY rel_path")]

    def library_track(self, rel_path: str) -> dict[str, Any] | None:
        """The library track at this path, if there's one."""
        rows = self._rows("SELECT * FROM library_tracks WHERE rel_path = ?", (rel_path,))
        return dict(rows[0]) if rows else None

    def library_tracks_from(self, source: str, source_id: str) -> list[dict[str, Any]]:
        """Library tracks with this MUSICORG_SOURCE and MUSICORG_SOURCE_ID (step 09b: is
        this video in the library already?)."""
        rows = self._rows(
            "SELECT * FROM library_tracks WHERE source = ? AND source_id = ? ORDER BY rel_path",
            (source, source_id),
        )
        return [dict(row) for row in rows]

    def library_tracks_with_source_id(self, source_id: str) -> list[dict[str, Any]]:
        """Library tracks from this video, whatever their MUSICORG_SOURCE (step 09d)."""
        rows = self._rows(
            "SELECT * FROM library_tracks WHERE source_id = ? ORDER BY rel_path", (source_id,)
        )
        return [dict(row) for row in rows]

    def library_tracks_of_videos(self, video_ids: Iterable[str]) -> list[dict[str, Any]]:
        """Library tracks from any of these videos: the table is read once for every five
        hundred, not once for each (2026-12-24: thousands may wait for a playlist)."""
        wanted = list(dict.fromkeys(video_ids))
        found: list[dict[str, Any]] = []
        for start in range(0, len(wanted), 500):
            some = wanted[start : start + 500]
            marks = ", ".join("?" * len(some))
            found += self._rows(
                f"SELECT * FROM library_tracks WHERE source_id IN ({marks}) ORDER BY rel_path",
                tuple(some),
            )
        return [dict(row) for row in found]

    def set_track_details(self, rows: Iterable[dict[str, Any]]) -> set[str]:
        """Store what the app shows for a track (`browse`), with the size and mtime it
        was read at. Each row: rel_path, size, mtime_ns, title, artist, album,
        details_json, and `was`: the size, mtime_ns and details_json of the row it was
        worked out from. A track whose row isn't that any more (a job has written the song
        again meanwhile) is left as it is (2026-12-23: the disk is checked behind the
        engine's other work). Returns the paths stored."""
        batch = list(rows)
        stored: set[str] = set()
        if not batch:
            return stored
        with self._writing_songs() as conn:
            for r in batch:
                done = conn.execute(
                    "UPDATE library_tracks SET size = ?, mtime_ns = ?, title = ?, artist = ?, "
                    "album = ?, details_json = ? WHERE rel_path = ? "
                    "AND size = ? AND mtime_ns = ? AND details_json IS ?",
                    (r["size"], r["mtime_ns"], r["title"], r["artist"], r["album"],
                     r["details_json"], r["rel_path"], *r["was"]),
                )  # fmt: skip
                if done.rowcount:
                    stored.add(r["rel_path"])
        return stored

    def remove_library_tracks(self, rel_paths: Iterable[str]) -> int:
        batch = [(p,) for p in rel_paths]
        if not batch:
            return 0
        with self._writing_songs() as conn:
            conn.executemany("DELETE FROM library_tracks WHERE rel_path = ?", batch)
        return len(batch)

    def library_track_count(self) -> int:
        rows = self._rows("SELECT COUNT(*) AS n FROM library_tracks")
        return int(rows[0]["n"]) if rows else 0

    def only_copy_count(self) -> int:
        """How many of the library's tracks are kept as only copies, counted by SQLite
        (2026-12-23: `library.status` read every track, its details and all, to count them)."""
        rows = self._rows("SELECT COUNT(*) AS n FROM library_tracks WHERE only_copy != 0")
        return int(rows[0]["n"]) if rows else 0


def _candidate(row: sqlite3.Row) -> dict[str, Any]:
    return {
        "id": row["id"],
        "video_id": row["video_id"],
        "payload": json.loads(row["payload_json"]),
        "score": row["score"],
        "reasons": json.loads(row["reasons_json"]),
    }


def _pasted_first(options: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """`options` (best first) with the owner's pasted link, if one is marked, moved to
    the front. The rest keep their order; with no mark nothing moves."""
    return sorted(options, key=lambda c: 0 if c["payload"].get(PASTED) else 1)


def _to_row(item: dict[str, Any]) -> dict[str, Any]:
    row = dict(item)
    for column in _JSON_COLUMNS:
        if column in row and not isinstance(row[column], str):
            row[column] = json.dumps(row[column], ensure_ascii=False)
    return row


def _from_row(row: sqlite3.Row) -> dict[str, Any]:
    item = dict(row)
    for column in _JSON_COLUMNS:
        if isinstance(item.get(column), str):
            item[column] = json.loads(item[column])
    return item


def _damaged(path: Path, exc: Exception) -> LibraryIndexError:
    return LibraryIndexError(
        f"The library's index ({path}) can't be read ({exc}). It's only a cache: run "
        "`musicorg index rebuild` to make it again. Your music and decisions are safe."
    )


# How many times this process has written each index's songs (`Index.songs_stamp`).
_SONGS_WRITTEN: dict[Path, int] = {}
_SONGS_LOCK = threading.Lock()

TIDY_LEAST_BYTES = 64 * 1024 * 1024
TIDY_ROOM_BYTES = 1024 * 1024 * 1024
_KEPT_FOR_GOOD_SQL = " OR ".join(
    f"substr(query_key, 1, {len(prefix)}) = '{prefix}'" for prefix in KEPT_FOR_GOOD
)
# The connection a VACUUM is running on, and its thread's id, while it runs (`Index.vacuum`).
# The thread tidying an index (`_giving_way`), and whether anything else has wanted one
# meanwhile, which stops it.
_TIDIER: list[int | None] = [None]
_WANTED = threading.Event()


class GaveWay(Exception):
    """The index's tidying stopped, with nothing changed, for something else that wanted it."""


@contextmanager
def _giving_way(conn: sqlite3.Connection) -> Iterator[None]:
    """Tidy the index, stopping at once, with nothing changed (GaveWay), when anything else
    in this engine wants an index meanwhile (`Index.conn`): it's asked between SQLite's
    steps, so anything that wanted the index since this began, however early, is seen;
    `conn` only says so, and never touches this connection from another thread."""
    _WANTED.clear()
    _TIDIER[0] = threading.get_ident()
    conn.set_progress_handler(_give_way_step, 1000)
    try:
        yield
    except sqlite3.OperationalError as exc:
        if "interrupt" in str(exc).lower():
            raise GaveWay from exc
        raise
    finally:
        conn.set_progress_handler(None, 0)
        _TIDIER[0] = None


def _statements(script: str) -> list[str]:
    """The statements of `_TABLES`, one by one (none of them has a ";" of its own)."""
    return [one.strip() for one in script.split(";") if one.strip()]


def _give_way_step() -> int:
    """SQLite's progress handler while an index is tidied: not 0 stops it."""
    return 1 if _WANTED.is_set() else 0


def _prune_before() -> str:
    return (datetime.now(UTC) - timedelta(days=PRUNE_AFTER_DAYS)).strftime("%Y-%m-%dT%H:%M:%SZ")


def _packed(text: str) -> tuple[str, bytes]:
    """An answer as it's kept compressed: `response_json` is `null` (what an engine from
    before 2026-12-23 reads, as nothing kept), `response_z` the answer, zlib-compressed."""
    return "null", zlib.compress(text.encode("utf-8"), 6)


def _answer(row: sqlite3.Row) -> Any:
    packed = row["response_z"] if "response_z" in row.keys() else None
    if packed is not None:
        try:
            return json.loads(zlib.decompress(packed).decode("utf-8"))
        except (zlib.error, UnicodeDecodeError, ValueError):
            return None  # as good as not kept: it's asked for again
    return json.loads(row["response_json"])


def _put_library_tracks(conn: sqlite3.Connection, rows: list[dict[str, Any]]) -> None:
    """Library tracks into the table, within the caller's transaction."""
    if not rows:
        return
    columns = list(rows[0])
    sql = (
        f"INSERT OR REPLACE INTO library_tracks ({', '.join(columns)}) "
        f"VALUES ({', '.join('?' for _ in columns)})"
    )
    conn.executemany(sql, [tuple(row[c] for c in columns) for row in rows])


def open_index(paths: LibraryPaths, *, write: bool) -> Index:
    """The library's index. Open it for writing only while holding the library's lock."""
    return Index(paths, write=write)


def open_for_rebuild(paths: LibraryPaths) -> Index:
    """The index, opened to be made again (`musicorg index rebuild`, `library.rebuild`).
    One that can't be opened at all (cut short, not a database) is set aside beside it
    first, never over another, and a new one is made: until 2026-12-23 the rebuild its own
    message asked for failed on it the same way. Needs the library's lock."""
    try:
        return Index(paths, write=True)
    except LibraryIndexError as exc:
        if not _is_damage(exc.__cause__):
            raise  # busy, or another engine's: never set aside (2026-12-23)
        aside = _set_aside(paths.index_file)
        log.warning("The index couldn't be opened (%s): set aside as %s, and made again",
                    exc.message, aside.name)  # fmt: skip
        return Index(paths, write=True)


def _is_damage(exc: BaseException | None) -> bool:
    """SQLite's own word that the file is damaged or isn't a database (SQLITE_CORRUPT,
    SQLITE_NOTADB), as opposed to one that's busy ("database is locked"), which is never set
    aside. An error without SQLite's code is taken as damage only if it's no `OperationalError`."""
    if not isinstance(exc, sqlite3.DatabaseError):
        return False
    code = getattr(exc, "sqlite_errorcode", None)
    if isinstance(code, int):
        return code & 0xFF in (11, 26)
    return not isinstance(exc, sqlite3.OperationalError)


def _set_aside(path: Path) -> Path:
    """`index.sqlite` (and its -wal and -shm) moved to `index.sqlite.damaged-<time>`."""
    stamp = datetime.now(UTC).strftime("%Y%m%d-%H%M%S")
    ends = ("", "-wal", "-shm")
    n = 1
    while True:
        aside = path.with_name(f"{path.name}.damaged-{stamp}" + (f"-{n}" if n > 1 else ""))
        if not any(aside.with_name(aside.name + end).exists() for end in ends):
            break
        n += 1
    for end in ("-wal", "-shm", ""):  # the database itself last
        here = path.with_name(path.name + end)
        if here.exists():
            os.rename(here, aside.with_name(aside.name + end))
    return aside


# ---- queue.sqlite (step 09a) -----------------------------------------------------------

QUEUE_SCHEMA_VERSION = 1
# Jobs the owner asks for one at a time and waits on (the app's Download, Save Video and
# Edit Details). They run before the batches that work through the whole library.
FIRST_KINDS = ("download", "edit", "remove", "share")
# Of those, the ones that only work on files here (no YouTube): they run first of all,
# even at the daily limit or while YouTube has paused us, so an Edit Details or a Delete
# never waits hours behind a long Download Automatically.
LOCAL_FIRST_KINDS = ("edit", "remove", "share")
# The kinds that ask nothing of anyone (2026-12-24): a pause by YouTube, its rest or a hold
# doesn't stop them, and they go in the pause between two downloads, so a folder copied in
# doesn't wait days behind a long list of songs. One adopt does ask the music service (a
# rip copied in with its match's official details): it waits as the downloads do.
HERE_KINDS = (*LOCAL_FIRST_KINDS, "adopt", "tidy")
_ASKS_NOTHING = (
    f"(kind IN ({', '.join(repr(kind) for kind in HERE_KINDS)}) "
    "AND json_extract(payload_json, '$.ops[0].action') IS NOT 'adopt_details')"
)
# A song to download from SoundCloud (2026-12-27): it's never YouTube that's asked for it, so
# YouTube's pause doesn't hold it. The same jobs as `queue._from_soundcloud` says are.
_FROM_SOUNDCLOUD = (
    "(kind = 'download' AND COALESCE("
    "json_extract(payload_json, '$.ops[0].params.video_id'), "
    "json_extract(payload_json, '$.ops[0].params.candidate.video_id'), "
    "json_extract(payload_json, '$.video_id')) GLOB 'sc:[0-9]*')"
)

_QUEUE_TABLES = """
CREATE TABLE jobs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    batch_id TEXT NOT NULL,
    plan_id TEXT,
    kind TEXT NOT NULL,
    item_id TEXT,
    payload_json TEXT NOT NULL DEFAULT '{}',
    state TEXT NOT NULL DEFAULT 'queued',
    attempts INTEGER NOT NULL DEFAULT 0,
    next_attempt_at TEXT,
    last_error TEXT,
    reason TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);
CREATE INDEX jobs_state ON jobs (state, next_attempt_at);
CREATE INDEX jobs_batch ON jobs (batch_id, state);
CREATE TABLE queue_meta (
    key TEXT PRIMARY KEY,
    value TEXT
);
"""
# What `tally` is answered from (2026-12-29): how a kind of job stands was read out of every job
# there ever was, plans and all, 25 s on the busy disk as the app opened. A queue made before
# them is given them the next time it's opened for writing; only the time taken changes.
# **`jobs_kind` is only for a question that names no state.** SQLite, with nothing measured of the
# table, takes it for one that does too, and reads every download there ever was to find the few
# waiting: those questions say `+kind`, which no index is used for (`jobs_state` answers them).
# `jobs_plan` is for "was this plan put in already?", asked by every Download, Edit Details and
# Delete, which read every job too.
_QUEUE_INDEXES = {
    "jobs_kind": "CREATE INDEX IF NOT EXISTS jobs_kind ON jobs (kind)",
    "jobs_batch_kind": "CREATE INDEX IF NOT EXISTS jobs_batch_kind ON jobs (batch_id, kind, state)",
    "jobs_plan": "CREATE INDEX IF NOT EXISTS jobs_plan ON jobs (plan_id)",
}
_JOB_COLUMNS = ("id", "batch_id", "plan_id", "kind", "item_id", "payload_json", "state",
                "attempts", "next_attempt_at", "last_error", "reason", "created_at",
                "updated_at")  # fmt: skip


class QueueStore:
    """queue.sqlite: the jobs, and `queue_meta` (the pause flag, the YouTube pause, the
    rolling 24-hour download count). Not a cache: never deleted by a rebuild.

    `write=False` opens it read-only (a missing file reads as an empty queue). `queue
    pause`/`resume` write the flag without the library's lock, so they open it with
    `write=True`; SQLite's own locking keeps the two writers apart. The logic lives in
    musicorg.queue; this class only stores.
    """

    def __init__(self, paths: LibraryPaths, *, write: bool) -> None:
        self.paths = paths
        self.path = paths.queue_file
        self.write = write
        self._conn: sqlite3.Connection | None = None
        if write:
            self._prepare()

    def _connection(self) -> sqlite3.Connection | None:
        if self._conn is None:
            try:
                if self.write:
                    conn = sqlite3.connect(self.path, timeout=30)
                else:
                    if not self.path.exists():
                        return None
                    conn = sqlite3.connect(f"{self.path.as_uri()}?mode=ro", uri=True, timeout=30)
                conn.row_factory = sqlite3.Row
            except sqlite3.Error as exc:
                raise _queue_damaged(self.path, exc) from exc
            self._conn = conn
        return self._conn

    def _prepare(self) -> None:
        conn = self._connection()
        assert conn is not None
        try:
            conn.execute("PRAGMA journal_mode = WAL")
            version = conn.execute("PRAGMA user_version").fetchone()[0]
            if version == 0:
                tables = conn.execute(
                    "SELECT name FROM sqlite_master WHERE type = 'table'"
                ).fetchall()
                if not tables:
                    with conn:
                        conn.executescript(_QUEUE_TABLES)
                        conn.execute(f"PRAGMA user_version = {QUEUE_SCHEMA_VERSION}")
                    self._add_indexes(conn)
                    return
        except sqlite3.DatabaseError as exc:
            raise _queue_damaged(self.path, exc) from exc
        if version != QUEUE_SCHEMA_VERSION:
            raise LibraryIndexError(
                f"The library's queue ({self.path}) was made by a different version of Bear "
                "Media. Update the engine to the version that made it."
            )
        self._add_indexes(conn)

    def _add_indexes(self, conn: sqlite3.Connection) -> None:
        """The indexes a queue made before them hasn't. Without them it's only slower, so one
        that can't be made now (a full disk, another writer) waits for the next time."""
        try:
            rows = conn.execute("SELECT name FROM sqlite_master WHERE type = 'index'")
            missing = _QUEUE_INDEXES.keys() - {str(row["name"]) for row in rows}
            if not missing:
                return
            # Read from the disk before anything is locked: another writer isn't kept waiting.
            conn.execute("SELECT MAX(kind), MAX(batch_id), MAX(state) FROM jobs").fetchone()
            for name in sorted(missing):
                conn.execute(_QUEUE_INDEXES[name])
            conn.commit()
        except sqlite3.Error as exc:
            log.info("index: the queue's new indexes wait for the next time (%s)", exc)

    def close(self) -> None:
        if self._conn is not None:
            self._conn.close()
            self._conn = None

    def __enter__(self) -> QueueStore:
        return self

    def __exit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        tb: TracebackType | None,
    ) -> None:
        self.close()

    def _rows(self, sql: str, params: Iterable[Any] = ()) -> list[sqlite3.Row]:
        conn = self._connection()
        if conn is None:
            return []
        try:
            return conn.execute(sql, tuple(params)).fetchall()
        except sqlite3.OperationalError as exc:
            if "no such table" in str(exc):
                return []
            raise _queue_damaged(self.path, exc) from exc
        except sqlite3.DatabaseError as exc:
            raise _queue_damaged(self.path, exc) from exc

    @contextmanager
    def _writing(self) -> Iterator[sqlite3.Connection]:
        if not self.write:
            raise RuntimeError("the queue was opened read-only")
        conn = self._connection()
        assert conn is not None
        try:
            with conn:
                yield conn
        except sqlite3.DatabaseError as exc:
            raise _queue_damaged(self.path, exc) from exc

    # ---- jobs --------------------------------------------------------------------------

    def add_jobs(self, jobs: Iterable[dict[str, Any]], now: str) -> list[int]:
        """Queue jobs (dicts with batch_id, plan_id, kind, item_id and payload). Returns
        their ids, in order."""
        ids = []
        with self._writing() as conn:
            for job in jobs:
                cur = conn.execute(
                    "INSERT INTO jobs (batch_id, plan_id, kind, item_id, payload_json, state, "
                    "created_at, updated_at) VALUES (?, ?, ?, ?, ?, 'queued', ?, ?)",
                    (job["batch_id"], job.get("plan_id"), job["kind"], job.get("item_id"),
                     json.dumps(job.get("payload") or {}, ensure_ascii=False), now, now),
                )  # fmt: skip
                ids.append(int(cur.lastrowid or 0))
        return ids

    def job(self, job_id: int) -> dict[str, Any] | None:
        rows = self._rows("SELECT * FROM jobs WHERE id = ?", (job_id,))
        return _job(rows[0]) if rows else None

    def jobs(
        self,
        *,
        state: str | None = None,
        batch_id: str | None = None,
        plan_id: str | None = None,
        kind: str | None = None,
        states: Sequence[str] | None = None,
    ) -> list[dict[str, Any]]:
        """Jobs, by id; of a kind, plan, state, batch, or any of `states` (2026-12-23:
        looked up by the jobs' index, where the downloads asked for were found by reading
        every job, 8,559 for the owner, and keeping the few still under way)."""
        where, params = [], []
        if states is not None:
            where.append(f"state IN ({', '.join('?' for _ in states)})")
            params.extend(states)
        if kind is not None:
            alone = states is None and state is None and batch_id is None and plan_id is None
            where.append("kind = ?" if alone else "+kind = ?")  # `_QUEUE_INDEXES`
            params.append(kind)
        if plan_id is not None:
            where.append("plan_id = ?")
            params.append(plan_id)
        if state is not None:
            where.append("state = ?")
            params.append(state)
        if batch_id is not None:
            where.append("batch_id = ?")
            params.append(batch_id)
        sql = "SELECT * FROM jobs" + (f" WHERE {' AND '.join(where)}" if where else "")
        return [_job(row) for row in self._rows(sql + " ORDER BY id", params)]

    def last_words(self, kind: str, *, state: str, naming: str) -> list[str]:
        """What jobs of this kind in this state last said (`last_error`), of those with
        `naming` anywhere in what they were to do: read without taking every job apart."""
        rows = self._rows(
            "SELECT last_error FROM jobs WHERE +kind = ? AND state = ? "
            "AND last_error IS NOT NULL AND instr(payload_json, ?) > 0 ORDER BY id",
            (kind, state, json.dumps(naming, ensure_ascii=False)),
        )
        return [row["last_error"] for row in rows]

    def last_said_by(self, kind: str, words: str, *, state: str, naming: str) -> bool:
        """Whether the last job of this kind that ended in these words had `naming` in what it
        was to do."""
        rows = self._rows(
            "SELECT instr(payload_json, ?) > 0 AS its FROM jobs WHERE +kind = ? AND state = ? "
            "AND last_error = ? ORDER BY updated_at DESC, id DESC LIMIT 1",
            (json.dumps(naming, ensure_ascii=False), kind, state, words),
        )
        return bool(rows and rows[0]["its"])

    def next_ready(
        self,
        now: str,
        last: Sequence[int] = (),
        held: Sequence[str] = (),
        *,
        here: bool = False,
        soundcloud: bool = False,
        behind: Sequence[int] = (),
    ) -> dict[str, Any] | None:
        """The next queued job whose retry time (if any) has come: the oldest of the
        kinds the owner asks for one at a time and waits on (`FIRST_KINDS`), then the
        oldest of the rest. So saving one song isn't stuck behind an hour-long run
        through the whole library. The jobs in `last` (downloads YouTube has just
        refused) come after every other, in that order: the queue tries a different one
        first. The jobs in `behind` come after the others of their own sort, in that order
        (refused too, but something has come since: a song asked for isn't put behind the
        whole library's work). Jobs of the kinds in `held` wait (the 256 swap's, while its
        sign-in is a problem). With `here`, only the jobs that ask nothing of anyone
        (`HERE_KINDS`), and with `soundcloud` beside it, SoundCloud's songs too."""
        local = ", ".join("?" for _ in LOCAL_FIRST_KINDS)
        first = ", ".join("?" for _ in FIRST_KINDS)
        later = ", ".join("?" for _ in last) or "NULL"
        placed = [*last, *behind]
        places = " ".join(f"WHEN ? THEN {n}" for n in range(1, 1 + len(placed)))
        place = f"CASE id {places} ELSE 0 END, " if placed else ""
        rows = self._rows(
            "SELECT * FROM jobs WHERE state = 'queued' "
            "AND (next_attempt_at IS NULL OR next_attempt_at <= ?) "
            f"{_not_of(held)}{_only(here, soundcloud)}"
            f"ORDER BY CASE WHEN kind IN ({local}) THEN 0 WHEN id IN ({later}) THEN 3 "
            f"WHEN kind IN ({first}) THEN 1 ELSE 2 END, {place}id LIMIT 1",
            (now, *held, *LOCAL_FIRST_KINDS, *last, *FIRST_KINDS, *placed),
        )
        return _job(rows[0]) if rows else None

    def next_retry_at(
        self, held: Sequence[str] = (), *, here: bool = False, soundcloud: bool = False
    ) -> str | None:
        """When the earliest queued job that's waiting to retry can run (of the kinds
        not `held`; with `here`, of the jobs that ask nothing of anyone, and with
        `soundcloud`, of SoundCloud's songs too)."""
        rows = self._rows(
            "SELECT MIN(next_attempt_at) AS t FROM jobs "
            f"WHERE state = 'queued' AND next_attempt_at IS NOT NULL {_not_of(held)}"
            f"{_only(here, soundcloud)}",
            tuple(held),
        )
        return rows[0]["t"] if rows else None

    def first_try_at(self, kind: str) -> str | None:
        """When the first queued job of this kind may be tried; None when one may be now."""
        rows = self._rows(
            "SELECT MIN(COALESCE(next_attempt_at, '')) AS at FROM jobs "
            "WHERE state = 'queued' AND +kind = ?",
            (kind,),
        )
        return (rows[0]["at"] or None) if rows else None

    def standing(self, kind: str, states: Sequence[str]) -> list[tuple[int, str, Any, Any]]:
        """Each job of a kind in one of `states`: its id, its state, and why (`reason`,
        `last_error`). All that can change of a job once it's queued, without reading what
        each is made of (`queue.downloads_since`)."""
        marks = ", ".join("?" for _ in states)
        rows = self._rows(
            f"SELECT id, state, reason, last_error FROM jobs WHERE state IN ({marks}) "
            "AND +kind = ? ORDER BY id",
            (*states, kind),
        )
        return [(row["id"], row["state"], row["reason"], row["last_error"]) for row in rows]

    def count_queued(self, kinds: Sequence[str]) -> int:
        """How many jobs of these kinds are queued."""
        if not kinds:
            return 0
        marks = ", ".join("?" for _ in kinds)
        rows = self._rows(
            f"SELECT COUNT(*) AS n FROM jobs WHERE state = 'queued' AND +kind IN ({marks})",
            tuple(kinds),
        )
        return int(rows[0]["n"]) if rows else 0

    def soundcloud_songs(self) -> int:
        """How many songs from SoundCloud are on their way: waiting, or downloading now."""
        rows = self._rows(
            "SELECT COUNT(*) AS n FROM jobs WHERE state IN ('queued', 'running') "
            f"AND {_FROM_SOUNDCLOUD}"
        )
        return int(rows[0]["n"]) if rows else 0

    def tally(self, kind: str) -> tuple[str | None, dict[str, int]]:
        """The newest batch of one kind of job, and how many of its jobs are in each
        state (`queue.tally`)."""
        rows = self._rows(
            "SELECT batch_id FROM jobs WHERE kind = ? ORDER BY id DESC LIMIT 1", (kind,)
        )
        if not rows:
            return None, {}
        batch_id = str(rows[0]["batch_id"])
        return batch_id, self.tally_of(kind, batch_id)

    def tally_of(self, kind: str, batch_id: str) -> dict[str, int]:
        """How many of one batch's jobs of a kind are in each state."""
        counted = self._rows(
            "SELECT state, COUNT(*) AS n FROM jobs WHERE kind = ? AND batch_id = ? GROUP BY state",
            (kind, batch_id),
        )
        return {str(row["state"]): int(row["n"]) for row in counted}

    def batches(self, kind: str) -> list[str]:
        """The batches with jobs of a kind, the newest first."""
        rows = self._rows(
            "SELECT batch_id FROM jobs WHERE kind = ? GROUP BY batch_id ORDER BY MAX(id) DESC",
            (kind,),
        )
        return [str(row["batch_id"]) for row in rows]

    def copies(self, batch_id: str) -> tuple[int, int]:
        """Of a batch of songs copied in (`queue.copied`): how many have been, and how many
        jobs aren't over. A song the library had already is only linked to it, and isn't
        counted as copied."""
        rows = self._rows(
            "SELECT state, COUNT(*) AS n FROM jobs WHERE batch_id = ? AND (state != 'done' OR "
            "json_extract(payload_json, '$.ops[0].action') IS NOT 'adopt_duplicate') "
            "GROUP BY state",
            (batch_id,),
        )
        states = {str(row["state"]): int(row["n"]) for row in rows}
        return states.get("done", 0), states.get("queued", 0) + states.get("running", 0)

    def first_waiting(self, batch_id: str) -> dict[str, Any] | None:
        """The first of a batch's jobs that's waiting, one that has been tried before others."""
        rows = self._rows(
            "SELECT * FROM jobs WHERE batch_id = ? AND state = 'queued' "
            "ORDER BY next_attempt_at IS NULL, id LIMIT 1",
            (batch_id,),
        )
        return _job(rows[0]) if rows else None

    def update_job(self, job_id: int, now: str, **fields: Any) -> None:
        """Set some of a job's columns (state, attempts, next_attempt_at, last_error,
        reason)."""
        allowed = {"state", "attempts", "next_attempt_at", "last_error", "reason"}
        unknown = set(fields) - allowed
        if unknown:
            raise ValueError(f"can't set {', '.join(sorted(unknown))} on a job")
        sets = ", ".join(f"{name} = ?" for name in fields)
        with self._writing() as conn:
            conn.execute(
                f"UPDATE jobs SET {sets}, updated_at = ? WHERE id = ?",
                (*fields.values(), now, job_id),
            )

    def bring_forward(self, later_than: str, now: str) -> int:
        """Queued jobs to retry later than `later_than` may go at `now` (2026-12-23: dated by
        a clock that was ahead). How many there were."""
        with self._writing() as conn:
            done = conn.execute(
                "UPDATE jobs SET next_attempt_at = ?, updated_at = ? "
                "WHERE state = 'queued' AND next_attempt_at > ?",
                (now, now, later_than),
            )
            return done.rowcount

    def counts(self) -> dict[str, int]:
        rows = self._rows("SELECT state, COUNT(*) AS n FROM jobs GROUP BY state")
        return {row["state"]: int(row["n"]) for row in rows}

    def open_jobs(self, batch_id: str) -> int:
        """How many of a batch's jobs are queued or running."""
        rows = self._rows(
            "SELECT COUNT(*) AS n FROM jobs WHERE batch_id = ? AND state IN ('queued', 'running')",
            (batch_id,),
        )
        return int(rows[0]["n"]) if rows else 0

    def cancel_job(self, job_id: int, now: str, *, states: tuple[str, ...]) -> bool:
        """Mark one job `cancelled`, if it's in one of `states`. False if it wasn't (it
        started, or ended, meanwhile)."""
        marks = ", ".join("?" for _ in states)
        with self._writing() as conn:
            cur = conn.execute(
                f"UPDATE jobs SET state = 'cancelled', updated_at = ? "
                f"WHERE id = ? AND state IN ({marks})",
                (now, job_id, *states),
            )
        return cur.rowcount == 1

    def cancel_queued(self, batch_id: str, now: str, kind: str | None = None) -> int:
        """Cancel a batch's jobs that haven't started: all of them, or those of one kind."""
        with self._writing() as conn:
            cur = conn.execute(
                "UPDATE jobs SET state = 'cancelled', updated_at = ? "
                "WHERE batch_id = ? AND state = 'queued' AND (? IS NULL OR kind = ?)",
                (now, batch_id, kind, kind),
            )
        return cur.rowcount

    # ---- queue_meta ----------------------------------------------------------------------

    def meta(self, key: str) -> str | None:
        rows = self._rows("SELECT value FROM queue_meta WHERE key = ?", (key,))
        return rows[0]["value"] if rows else None

    def set_meta(self, key: str, value: str | None) -> None:
        with self._writing() as conn:
            if value is None:
                conn.execute("DELETE FROM queue_meta WHERE key = ?", (key,))
            else:
                conn.execute(
                    "INSERT OR REPLACE INTO queue_meta (key, value) VALUES (?, ?)", (key, value)
                )


def _not_of(kinds: Sequence[str]) -> str:
    """An SQL condition leaving out jobs of `kinds` (one "?" each), or nothing. Never
    `NOT IN (NULL)`, which leaves out every row."""
    return f"AND kind NOT IN ({', '.join('?' for _ in kinds)}) " if kinds else ""


def _only(here: bool, soundcloud: bool) -> str:
    """An SQL condition for the jobs that ask nothing of anyone, with SoundCloud's songs
    beside them if `soundcloud`; or nothing, for every job."""
    if not here:
        return ""
    if soundcloud:
        return f"AND ({_ASKS_NOTHING} OR {_FROM_SOUNDCLOUD}) "
    return f"AND {_ASKS_NOTHING} "


def _job(row: sqlite3.Row) -> dict[str, Any]:
    job = {name: row[name] for name in _JOB_COLUMNS}
    job["payload"] = json.loads(job.pop("payload_json") or "{}")
    return job


def _queue_damaged(path: Path, exc: Exception) -> LibraryIndexError:
    return LibraryIndexError(
        f"The library's queue ({path}) can't be read ({exc}). It isn't a cache, so it's left "
        "as it is: make a copy of it, then ask for help."
    )


def open_queue(paths: LibraryPaths, *, write: bool) -> QueueStore:
    """queue.sqlite. `queue run` opens it for writing while holding the library's lock;
    `queue pause`/`resume` write only the pause flag, without the lock."""
    return QueueStore(paths, write=write)
