"""index: index.sqlite, the rebuildable cache: schema version, WAL, read-only opens, stable
item ids, and plain-English errors for a damaged or newer index."""

from __future__ import annotations

import json
import sqlite3
import threading
import time
import unicodedata
from contextlib import closing
from datetime import UTC, datetime, timedelta
from typing import Any

import pytest

from musicorg import heard, lyrics, videolyrics, youtube
from musicorg import index as index_module
from musicorg.errors import LibraryIndexError
from musicorg.index import Index, item_id, open_index
from musicorg.library import Library


def an_item(source_id: str = "s_000000000001", rel: str = "A - B.mp3") -> dict[str, object]:
    return {
        "id": item_id(source_id, rel),
        "source_id": source_id,
        "rel_path": rel,
        "size": 10,
        "mtime_ns": 20,
        "ext": ".mp3",
        "parsed_version_json": ["remix:x"],
        "flags_json": [],
        "parse_confidence": 0.3,
        "scanned_at": "2026-09-29T00:00:00Z",
    }


def test_item_ids_are_stable() -> None:
    first = item_id("s_abc", "Folder/Song.mp3")
    assert first == item_id("s_abc", "Folder/Song.mp3")
    assert first.startswith("i_") and len(first) == 18
    assert first != item_id("s_abd", "Folder/Song.mp3")
    decomposed = unicodedata.normalize("NFD", "Café/Beyoncé.mp3")
    assert item_id("s_abc", decomposed) == item_id("s_abc", "Café/Beyoncé.mp3")


def test_a_new_index(lib: Library) -> None:
    with open_index(lib.paths, write=True) as index:
        conn = index.conn
        assert conn is not None
        assert conn.execute("PRAGMA user_version").fetchone()[0] == index_module.SCHEMA_VERSION
        assert conn.execute("PRAGMA journal_mode").fetchone()[0] == "wal"
        index.put_source("s_000000000001", "/rips", "2026-09-29T00:00:00Z")
        index.put_items([an_item()])
        item = index.item(item_id("s_000000000001", "A - B.mp3"))
    assert item is not None
    assert item["parsed_version_json"] == ["remix:x"]  # JSON columns come back as values
    assert item["state"] == "new"


def test_reading_while_a_writer_has_it_open(lib: Library) -> None:
    with open_index(lib.paths, write=True) as writer:
        writer.put_source("s_000000000001", "/rips", "2026-09-29T00:00:00Z")
        writer.put_items([an_item()])
        with open_index(lib.paths, write=False) as reader:
            assert reader.counts_by_state() == {"new": 1}
            assert reader.low_confidence_count(0.5) == 1
            with pytest.raises(RuntimeError, match="read-only"):
                reader.set_state(item_id("s_000000000001", "A - B.mp3"), "review")


def test_a_missing_index_reads_as_empty(lib: Library) -> None:
    lib.paths.index_file.unlink(missing_ok=True)
    with open_index(lib.paths, write=False) as reader:
        assert reader.counts_by_state() == {}
        assert reader.items() == []
        assert reader.library_track_count() == 0
    assert not lib.paths.index_file.exists()  # a read never creates it


def test_items_of_a_removed_source_go_with_it(lib: Library) -> None:
    with open_index(lib.paths, write=True) as index:
        index.put_source("s_000000000001", "/rips", "2026-09-29T00:00:00Z")
        index.put_items([an_item(rel=f"{n}.mp3") for n in range(3)])
        assert index.remove_source("s_000000000001") == 3
        assert index.items() == []


def test_a_newer_index_is_refused(lib: Library) -> None:
    with open_index(lib.paths, write=True) as index:
        assert index.conn is not None
        index.conn.execute(f"PRAGMA user_version = {index_module.SCHEMA_VERSION + 1}")
    with pytest.raises(LibraryIndexError, match="newer version"):
        Index(lib.paths, write=True)


def test_a_damaged_index_says_how_to_fix_it(lib: Library) -> None:
    lib.paths.index_file.write_bytes(b"this is not a database" * 100)
    for suffix in ("-wal", "-shm"):
        (lib.paths.index_file.parent / f"index.sqlite{suffix}").unlink(missing_ok=True)
    with pytest.raises(LibraryIndexError, match="musicorg index rebuild"):
        Index(lib.paths, write=True)
    with Index(lib.paths, write=False) as reader, pytest.raises(LibraryIndexError):
        reader.counts_by_state()


def damaged_further_in(lib: Library) -> None:
    """An index that opens (its first page is whole) but whose pages further in aren't."""
    with open_index(lib.paths, write=True) as index:
        index.put_library_tracks([{
            "rel_path": f"Music/A/{n:05d} {'x' * 200}.m4a", "musicorg_id": f"id{n}", "size": 1,
            "mtime_ns": 1, "title": "t" * 100, "artist": "a", "album": "b", "duration_s": 1.0,
            "source": None, "source_id": None, "only_copy": 0, "origin_path": None,
            "match": None,
        } for n in range(3000)])  # fmt: skip
        assert index.conn is not None
        index.conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    data = bytearray(lib.paths.index_file.read_bytes())
    page, middle = 4096, len(data) // 4096 // 2
    data[middle * page : (middle + 20) * page] = b"\xde\xad" * (10 * page)
    lib.paths.index_file.write_bytes(bytes(data))


def test_a_rebuild_sets_aside_an_index_damaged_further_in(lib: Library) -> None:
    """2026-12-23 (a second reading): an index that opens but is damaged further in failed
    every rebuild at its first DROP TABLE ("malformed"). Now it's set aside and made again."""
    damaged_further_in(lib)
    rows = [{"rel_path": "Music/A/Song.m4a", "musicorg_id": "one", "size": 1, "mtime_ns": 1,
             "title": "Song", "artist": "A", "album": None, "duration_s": 1.0, "source": None,
             "source_id": None, "only_copy": 0, "origin_path": None, "match": None}]  # fmt: skip
    with index_module.open_for_rebuild(lib.paths) as index:
        index.reset(library_tracks=rows)
        assert [t["musicorg_id"] for t in index.library_tracks()] == ["one"]
    aside = [p for p in lib.paths.index_file.parent.glob("index.sqlite.damaged-*")
             if not p.name.endswith(("-wal", "-shm"))]  # fmt: skip
    assert len(aside) == 1


def test_a_busy_index_is_never_set_aside(lib: Library, monkeypatch: pytest.MonkeyPatch) -> None:
    """Only a file SQLite itself calls damaged is set aside: never one that's busy."""
    with open_index(lib.paths, write=True) as index:
        index.put_source("s_000000000001", "/rips", "2026-09-29T00:00:00Z")
        index.put_items([an_item()])
    real = Index._prepare

    def busy(self: Index) -> None:
        raise index_module._damaged(self.path, sqlite3.OperationalError("database is locked"))

    monkeypatch.setattr(Index, "_prepare", busy)
    with pytest.raises(LibraryIndexError):
        index_module.open_for_rebuild(lib.paths)
    monkeypatch.setattr(Index, "_prepare", real)
    assert not list(lib.paths.index_file.parent.glob("index.sqlite.damaged-*"))
    with open_index(lib.paths, write=False) as index:
        assert len(index.items()) == 1


def test_an_index_that_wont_open_leaves_no_connection_open(lib: Library) -> None:
    """On Windows a file still open can't be renamed: a failed open closes what it opened."""
    lib.paths.index_file.write_bytes(b"this is not a database" * 100)
    opened: list[Index] = []
    real = Index.__init__

    def kept(self: Index, *args: Any, **kwargs: Any) -> None:
        opened.append(self)
        real(self, *args, **kwargs)

    with pytest.MonkeyPatch.context() as patch:
        patch.setattr(Index, "__init__", kept)
        with pytest.raises(LibraryIndexError):
            Index(lib.paths, write=True)
    assert opened and opened[0]._connections == []


def test_reset_empties_only_the_index(lib: Library) -> None:
    lib.paths.queue_file.write_bytes(b"queue")
    with open_index(lib.paths, write=True) as index:
        index.put_source("s_000000000001", "/rips", "2026-09-29T00:00:00Z")
        index.put_items([an_item()])
        index.reset()
        assert index.items() == []
        assert index.sources() == {}
    assert lib.paths.queue_file.read_bytes() == b"queue"
    with closing(sqlite3.connect(lib.paths.index_file)) as conn:
        assert conn.execute("PRAGMA user_version").fetchone() == (index_module.SCHEMA_VERSION,)


# ---- the order of an item's candidates --------------------------------------------------


def a_candidate(video_id: str, score: float, **payload: object) -> dict[str, object]:
    return {"id": f"c_{video_id}", "video_id": video_id, "score": score, "reasons": [],
            "payload": {"video_id": video_id, "title": video_id, **payload}}  # fmt: skip


def test_candidates_come_best_first_and_a_pasted_link_before_them(lib: Library) -> None:
    with open_index(lib.paths, write=True) as index:
        index.put_source("s_000000000001", "/rips", "2026-09-29T00:00:00Z")
        item = an_item()
        iid = str(item["id"])
        index.put_items([item])
        plain = [a_candidate("low", 0.61), a_candidate("tie1", 0.8), a_candidate("top", 0.97),
                 a_candidate("tie2", 0.8)]  # fmt: skip

        # No mark: the best score first, and equal scores in the order they were stored.
        index.set_match(iid, "review", [], plain)
        by_score = ["top", "tie1", "tie2", "low"]
        assert [c["video_id"] for c in index.candidates(iid)] == by_score
        assert [c["video_id"] for c in index.all_candidates()[iid]] == by_score
        # A mark that isn't true is no mark.
        index.set_match(iid, "review", [], [*plain, a_candidate("off", 0.3, pasted=False)])
        assert [c["video_id"] for c in index.candidates(iid)] == [*by_score, "off"]

        # The owner's pasted link, marked: first whatever its score, the rest as before.
        index.set_match(iid, "review", [], [*plain, a_candidate("link", 0.3, pasted=True)])
        assert [c["video_id"] for c in index.candidates(iid)] == ["link", *by_score]
        assert [c["video_id"] for c in index.all_candidates()[iid]] == ["link", *by_score]
        assert index.candidates(iid)[0]["score"] == 0.3  # its real score

        # A new match result replaces every row: nothing of the mark is left.
        index.set_match(iid, "review", [], [*plain, a_candidate("link", 0.3)])
        assert [c["video_id"] for c in index.candidates(iid)] == [*by_score, "link"]


# ---- the search cache, tidied (2026-12-23) ---------------------------------------------


def days_ago(days: float) -> str:
    return (datetime.now(UTC) - timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")


def plain_row(index: Index, key: str, answer: Any, fetched_at: str) -> None:
    """A row as an engine from before 2026-12-23 kept it (its own three columns)."""
    with index.transaction() as conn:
        conn.execute(
            "INSERT OR REPLACE INTO search_cache (query_key, fetched_at, response_json) "
            "VALUES (?, ?, ?)",
            (key, fetched_at, json.dumps(answer)),
        )


def old_engines_answer(lib: Library, key: str) -> Any:
    """What an engine from before 2026-12-23 reads of a row (its own `cached_search`)."""
    with closing(sqlite3.connect(lib.paths.index_file)) as conn:
        row = conn.execute(
            "SELECT fetched_at, response_json FROM search_cache WHERE query_key = ?", (key,)
        ).fetchone()
    return json.loads(row[1])


def test_a_packed_answer_reads_back_and_an_older_engine_takes_it_as_nothing_kept(
    lib: Library,
) -> None:
    answer = {"body": {"id": 1, "plainLyrics": "Made-up words\n" * 200}}
    with open_index(lib.paths, write=True) as index:
        index.put_search("lrclib get a", answer, packed=True)
        index.put_search("album b", [{"title": "B"}])
        assert index.cached_search("lrclib get a", max_age_days=1) == answer
        assert index.cached_search("album b", max_age_days=1) == [{"title": "B"}]
        assert index.conn is not None
        z = index.conn.execute(
            "SELECT response_z FROM search_cache WHERE query_key = 'lrclib get a'"
        ).fetchone()[0]
        assert len(z) < len(json.dumps(answer)) / 5
    assert old_engines_answer(lib, "lrclib get a") is None  # an older engine asks again
    assert old_engines_answer(lib, "album b") == [{"title": "B"}]
    # And what an older engine then keeps there is read as it kept it.
    with open_index(lib.paths, write=True) as index:
        plain_row(index, "lrclib get a", {"body": None}, days_ago(0))
        assert index.cached_search("lrclib get a", max_age_days=1) == {"body": None}
    # One that's damaged is as good as not kept.
    with open_index(lib.paths, write=True) as index, index.transaction() as conn:
        conn.execute(
            "UPDATE search_cache SET response_json = 'null', response_z = ? WHERE query_key = ?",
            (b"not zlib", "album b"),
        )
    with open_index(lib.paths, write=False) as reader:
        assert reader.cached_search("album b", max_age_days=1) is None


def test_an_index_from_an_older_engine_is_given_the_column_and_read_without_it(
    lib: Library,
) -> None:
    Index(lib.paths, write=True).close()  # its tables made
    with closing(sqlite3.connect(lib.paths.index_file)) as conn, conn:
        conn.execute("DROP TABLE search_cache")
        conn.execute("CREATE TABLE search_cache (query_key TEXT PRIMARY KEY, "
                     "fetched_at TEXT NOT NULL, response_json TEXT NOT NULL)")  # fmt: skip
        conn.execute("INSERT INTO search_cache VALUES ('album c', ?, '[1]')", (days_ago(0),))
    with open_index(lib.paths, write=False) as reader:  # read-only: nothing is added
        assert reader.cached_search("album c", max_age_days=1) == [1]
    with open_index(lib.paths, write=True) as index:
        index.put_search("lrclib get c", {"body": []}, packed=True)
        assert index.cached_search("lrclib get c", max_age_days=1) == {"body": []}
        assert index.cached_search("album c", max_age_days=1) == [1]


def test_answers_kept_before_are_slimmed_and_packed_a_few_at_a_time(lib: Library) -> None:
    record = {"id": 1, "trackName": "T", "lyricsfile": "x" * 3000, "syncedLyrics": "[00:01.00]A"}
    when = days_ago(3)
    with open_index(lib.paths, write=True) as index:
        for n in range(7):
            plain_row(index, f"lrclib get {n}", {"body": record}, when)
        plain_row(index, "lrclib search s", {"body": [record, record]}, when)
        plain_row(index, "lrclib get none", {"body": None}, when)
        plain_row(index, "album a", {"lyricsfile": "kept: not LRCLIB's"}, when)
        with index.transaction() as conn:
            conn.execute("INSERT INTO search_cache (query_key, fetched_at, response_json) "
                         "VALUES ('lrclib get bad', ?, '{not json')", (when,))  # fmt: skip
        after: str | None = ""
        rounds = done = 0
        while after is not None:
            did, after = index.repack(lyrics.CACHE_PREFIX, lyrics.slim_kept, after=after, most=3)
            done, rounds = done + did, rounds + 1
        assert done == 9 and rounds == 5  # ten rows, three at a time, and one that's let go
        slim = {"id": 1, "trackName": "T", "syncedLyrics": "[00:01.00]A"}
        assert index.cached_search("lrclib get 0", max_age_days=4) == {"body": slim}
        assert index.cached_search("lrclib search s", max_age_days=4) == {"body": [slim, slim]}
        assert index.cached_search("lrclib get none", max_age_days=4) == {"body": None}
        assert index.cached_search("lrclib get bad", max_age_days=4) is None
        assert index.cached_search("album a", max_age_days=4) == {
            "lyricsfile": "kept: not LRCLIB's"
        }
        assert index.conn is not None
        fetched = {row[0] for row in index.conn.execute(
            "SELECT fetched_at FROM search_cache WHERE query_key LIKE 'lrclib %'")}  # fmt: skip
        assert fetched == {when}  # each kept when it was fetched
        # Once all are kept so, one look finds none left.
        assert index.repack(lyrics.CACHE_PREFIX, lyrics.slim_kept) == (0, None)


def test_answers_past_their_time_are_let_go_but_never_those_kept_for_good(lib: Library) -> None:
    old, recent = days_ago(index_module.PRUNE_AFTER_DAYS + 1), days_ago(1)
    with open_index(lib.paths, write=True) as index:
        for n in range(5):
            plain_row(index, f"lrclib get {n}", {"body": None}, old)
        plain_row(index, "album new", [], recent)
        plain_row(index, "video lyrics 2 v1 s1", {"synced": "[00:01.00]A"}, days_ago(900))
        plain_row(index, "heard 1 v2", {"synced": "[00:01.00]B"}, days_ago(900))
        plain_row(index, "Heard 1 v3", {"synced": None}, old)  # not one of theirs: another case
        expired = index.expired_search()
        assert expired == ["Heard 1 v3", *(f"lrclib get {n}" for n in range(5))]
        assert index.prune_search(expired[:2]) == 2
        plain_row(index, "lrclib get 3", {"body": None}, recent)  # fetched again meanwhile
        assert index.prune_search([*expired, "heard 1 v2", "album new"]) == 3
        assert index.expired_search() == []
        assert index.conn is not None
        left = {row[0] for row in index.conn.execute("SELECT query_key FROM search_cache")}
    assert left == {"album new", "lrclib get 3", "video lyrics 2 v1 s1", "heard 1 v2"}


def test_letting_go_and_repacking_give_way_with_nothing_changed(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    old = days_ago(index_module.PRUNE_AFTER_DAYS + 1)
    with open_index(lib.paths, write=True) as index, index.transaction() as conn:
        conn.executemany(
            "INSERT INTO search_cache (query_key, fetched_at, response_json) VALUES (?, ?, ?)",
            [(f"lrclib get {n:04}", old, '{"body": {"id": 1}}') for n in range(400)],
        )
    steps = threading.Event()
    real = index_module._give_way_step

    def slowly() -> int:
        steps.set()
        time.sleep(0.01)
        return real()

    monkeypatch.setattr(index_module, "_give_way_step", slowly)
    for work in (
        lambda index: index.prune_search(index.expired_search()),
        lambda index: index.repack(lyrics.CACHE_PREFIX, lyrics.slim_kept, most=400),
    ):
        steps.clear()
        outcome: list[object] = []

        def tidy(work: Any = work, outcome: list[object] = outcome) -> None:
            with open_index(lib.paths, write=True) as index:
                try:
                    outcome.append(work(index))
                except index_module.GaveWay as gave:
                    outcome.append(gave)

        tidying = threading.Thread(target=tidy)
        tidying.start()
        assert steps.wait(10)
        with open_index(lib.paths, write=False) as reader:
            reader.cached_search("album a", max_age_days=1)
        tidying.join(10)
        assert len(outcome) == 1 and isinstance(outcome[0], index_module.GaveWay)
        with open_index(lib.paths, write=False) as reader:
            assert reader.conn is not None
            counted = reader.conn.execute(
                "SELECT COUNT(*), COUNT(response_z) FROM search_cache"
            ).fetchone()
        assert tuple(counted) == (400, 0)
    assert index_module._TIDIER[0] is None


def test_no_answer_is_believed_longer_than_the_cache_keeps_it() -> None:
    """Pruning goes by `PRUNE_AFTER_DAYS`: an answer believed longer would be let go while
    it's still good. Those kept for good are under their own keys, never pruned."""
    ages = [youtube.SEARCH_CACHE_DAYS, youtube.RADIO_CACHE_DAYS, youtube.ARTIST_PAGE_CACHE_DAYS,
            lyrics.CACHE_DAYS, videolyrics.CACHE_DAYS]  # fmt: skip
    assert max(ages) <= index_module.PRUNE_AFTER_DAYS
    assert heard.CACHE_DAYS > index_module.PRUNE_AFTER_DAYS  # under "heard ": kept for good
    assert videolyrics.TIMED_DAYS > index_module.PRUNE_AFTER_DAYS  # under "video lyrics "


def test_a_rebuild_keeps_the_answers_kept_for_good(lib: Library) -> None:
    with open_index(lib.paths, write=True) as index:
        plain_row(index, "video lyrics 2 v1 s1", {"synced": "[00:01.00]A"}, days_ago(400))
        plain_row(index, "heard 1 v2", {"synced": "[00:01.00]B"}, days_ago(2))
        index.put_search("heard 1 v3", {"synced": "[00:01.00]C"}, packed=True)
        index.put_search("album a", [1])
        index.reset()
        assert index.cached_search("album a", max_age_days=1) is None
        assert index.cached_search("video lyrics 2 v1 s1", max_age_days=36_500) == {
            "synced": "[00:01.00]A"
        }
        assert index.cached_search("heard 1 v2", max_age_days=36_500) == {"synced": "[00:01.00]B"}
        assert index.cached_search("heard 1 v3", max_age_days=36_500) == {"synced": "[00:01.00]C"}
    # As does one made by an engine before the column was.
    with closing(sqlite3.connect(lib.paths.index_file)) as conn, conn:
        conn.execute("DROP TABLE search_cache")
        conn.execute("CREATE TABLE search_cache (query_key TEXT PRIMARY KEY, "
                     "fetched_at TEXT NOT NULL, response_json TEXT NOT NULL)")  # fmt: skip
        conn.execute("INSERT INTO search_cache VALUES ('heard 1 v4', ?, '{\"synced\": null}')",
                     (days_ago(1),))  # fmt: skip
    with Index(lib.paths, write=True) as index:
        index.reset()
        assert index.cached_search("heard 1 v4", max_age_days=36_500) == {"synced": None}


def a_full_cache(index: Index, rows: int = 400) -> None:
    filler = "Made-up words for the cache to hold. " * 60
    with index.transaction() as conn:
        conn.executemany(
            "INSERT INTO search_cache (query_key, fetched_at, response_json) VALUES (?, ?, ?)",
            [(f"album {n}", days_ago(1), json.dumps(f"{n} {filler}")) for n in range(rows)],
        )


def pages(index: Index) -> int:
    assert index.conn is not None
    return int(index.conn.execute("PRAGMA page_count").fetchone()[0])


def test_the_index_is_tidied_when_theres_enough_to_give_back(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(index_module, "TIDY_LEAST_BYTES", 64 * 1024)
    with open_index(lib.paths, write=True) as index:
        a_full_cache(index)
        assert index.room_to_tidy() is None  # nothing to give back
        with index.transaction() as conn:
            conn.execute("DELETE FROM search_cache WHERE query_key != 'album 7'")
        before = pages(index)
        spare = index.room_to_tidy()
        assert spare is not None and spare > 0
        monkeypatch.setattr(index_module, "TIDY_ROOM_BYTES", 10**18)
        assert index.room_to_tidy() is None  # not without the room for it
        monkeypatch.setattr(index_module, "TIDY_ROOM_BYTES", 0)
        assert index.vacuum()
        assert index.cached_search("album 7", max_age_days=2) is not None
        assert pages(index) < before / 2
        assert index.room_to_tidy() is None


def test_tidying_gives_way_at_once_to_anything_that_wants_the_index(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    with open_index(lib.paths, write=True) as index:
        a_full_cache(index, rows=2000)
    steps = threading.Event()
    answer: list[bool] = []
    real = index_module._give_way_step

    def slowly() -> int:  # a VACUUM of minutes, as on the busy disk
        steps.set()
        time.sleep(0.01)
        return real()

    monkeypatch.setattr(index_module, "_give_way_step", slowly)

    def tidy() -> None:
        with open_index(lib.paths, write=True) as index:
            answer.append(index.vacuum())

    tidying = threading.Thread(target=tidy)
    tidying.start()
    assert steps.wait(10)
    began = time.monotonic()
    with open_index(lib.paths, write=False) as reader:  # anything at all: a read
        assert reader.cached_search("album 3", max_age_days=2) is not None
    tidying.join(10)
    assert answer == [False] and time.monotonic() - began < 5
    assert index_module._TIDIER[0] is None
    with open_index(lib.paths, write=False) as reader:
        assert reader.conn is not None
        assert reader.conn.execute("SELECT COUNT(*) FROM search_cache").fetchone()[0] == 2000


def test_wanting_the_index_before_tidying_began_is_no_reason_to_stop_it(lib: Library) -> None:
    with open_index(lib.paths, write=True) as index:
        a_full_cache(index, rows=50)
        index_module._WANTED.set()  # left from before
        assert index.vacuum()
        assert index_module._TIDIER[0] is None


def test_the_only_copies_are_counted_by_sqlite(lib: Library) -> None:
    """2026-12-23: `library.status` read every track, its details and all, to count them."""

    def track(n: int, only_copy: int) -> dict[str, Any]:
        return {"rel_path": f"Music/A/{n}.m4a", "musicorg_id": f"t_{n}", "size": 1,
                "mtime_ns": 1, "title": "T", "artist": "A", "album": None, "duration_s": 1.0,
                "source": "rip_copy", "source_id": None, "only_copy": only_copy,
                "origin_path": None, "details_json": None, "match": None}  # fmt: skip

    with open_index(lib.paths, write=True) as index:
        assert index.only_copy_count() == 0
        index.put_library_tracks([track(n, n % 3 == 0) for n in range(10)])
        assert (
            index.only_copy_count()
            == 4
            == sum(1 for row in index.library_tracks() if row["only_copy"])
        )


@pytest.mark.parametrize("stopped_by", [KeyboardInterrupt, sqlite3.OperationalError])
def test_a_rebuild_stopped_part_way_leaves_the_index_as_it_was(
    lib: Library, monkeypatch: pytest.MonkeyPatch, stopped_by: type[BaseException]
) -> None:
    """2026-12-23: each DROP of the rebuild's start was its own transaction, and the answers
    kept for good were only in memory until the end: a Ctrl-C or a crash there lost them."""
    with open_index(lib.paths, write=True) as index:
        plain_row(index, "video lyrics 2 v1 s1", {"synced": "[00:01.00]A"}, days_ago(400))
        plain_row(index, "heard 1 v2", {"synced": "[00:01.00]B"}, days_ago(2))
        plain_row(index, "album a", [1], days_ago(1))

        def stop(script: str) -> list[str]:
            raise stopped_by("stopped")  # after the tables are dropped, before they're made

        monkeypatch.setattr(index_module, "_statements", stop)
        with pytest.raises(stopped_by):
            index.reset()
    with closing(sqlite3.connect(lib.paths.index_file)) as conn:
        keys = {row[0] for row in conn.execute("SELECT query_key FROM search_cache")}
        assert conn.execute("PRAGMA foreign_keys").fetchone()[0] == 0  # (a new connection's)
    assert keys == {"video lyrics 2 v1 s1", "heard 1 v2", "album a"}
    monkeypatch.undo()
    with open_index(lib.paths, write=True) as index:
        assert index.conn is not None
        assert index.conn.execute("PRAGMA foreign_keys").fetchone()[0] == 1
        index.reset()
        assert index.cached_search("heard 1 v2", max_age_days=36_500) is not None
        assert index.cached_search("album a", max_age_days=36_500) is None


def test_two_engines_adding_the_column_at_once_dont_take_the_index_for_damaged(
    lib: Library, monkeypatch: pytest.MonkeyPatch
) -> None:
    Index(lib.paths, write=True).close()  # its tables made
    with closing(sqlite3.connect(lib.paths.index_file)) as conn, conn:
        conn.execute("DROP TABLE search_cache")
        conn.execute("CREATE TABLE search_cache (query_key TEXT PRIMARY KEY, "
                     "fetched_at TEXT NOT NULL, response_json TEXT NOT NULL)")  # fmt: skip
    first = Index(lib.paths, write=True)  # adds it
    real = Index._search_cache_columns
    looks: list[int] = []

    def as_it_was_a_moment_ago(self: Index) -> set[str]:
        looks.append(1)
        found = real(self)
        return found - {"response_z"} if len(looks) == 1 else found

    monkeypatch.setattr(Index, "_search_cache_columns", as_it_was_a_moment_ago)
    with Index(lib.paths, write=True) as second:  # it looked just before the first added it
        second.put_search("lrclib get a", {"body": None}, packed=True)
        assert second.cached_search("lrclib get a", max_age_days=1) == {"body": None}
    first.close()
    assert len(looks) == 2


def test_the_songs_of_many_videos_at_once(lib: Library) -> None:
    """2026-12-24: thousands may wait for a playlist as the library opens, and each was looked
    for by a reading of the whole table."""

    def track(n: int) -> dict[str, Any]:
        return {"rel_path": f"Music/A/{n:04}.m4a", "musicorg_id": f"t_{n}", "size": 1,
                "mtime_ns": 1, "title": "", "artist": "", "album": "", "duration_s": None,
                "source": "ytm", "source_id": f"v{n}", "only_copy": 0, "origin_path": None,
                "match": None}  # fmt: skip

    with open_index(lib.paths, write=True) as index:
        index.put_library_tracks([track(n) for n in range(1100)])
        asked: list[str] = []
        assert index.conn is not None
        index.conn.set_trace_callback(asked.append)
        found = index.library_tracks_of_videos([f"v{n}" for n in range(0, 2400, 2)])
        index.conn.set_trace_callback(None)
        assert {row["source_id"] for row in found} == {f"v{n}" for n in range(0, 1100, 2)}
        assert len(found) == 550 and len(asked) == 3
        assert index.library_tracks_of_videos([]) == []
