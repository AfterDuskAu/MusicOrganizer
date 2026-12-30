"""A film played from a torrent: the parts with no torrent in them, and the address a
player opens, served from a stand-in film. No torrent is ever joined in tests."""

from __future__ import annotations

import hashlib
import http.client
import socket
import sys
import threading
import time
import weakref
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from types import SimpleNamespace

import pytest

from musicorg import torrents
from musicorg.errors import ReplayMissError

HASH = "ab" * 20
F = torrents.FILM_PRIORITY  # the priority a film is fetched at, under what's asked for first


def test_no_torrent_is_joined_in_tests(tmp_path: Path) -> None:
    with pytest.raises(ReplayMissError):
        torrents.Player(tmp_path).play(HASH, None, [])


def test_a_magnet_link_is_built_from_the_id_and_trackers() -> None:
    assert torrents.magnet(HASH) == f"magnet:?xt=urn:btih:{HASH}"
    assert torrents.magnet(HASH, ["udp://t.example:80/a"]) == (
        f"magnet:?xt=urn:btih:{HASH}&tr=udp%3A%2F%2Ft.example%3A80%2Fa"
    )
    for wrong in ("", "xyz", HASH.upper(), HASH + "0"):
        with pytest.raises(torrents.TorrentError):
            torrents.magnet(wrong)


def test_a_film_is_given_the_public_trackers_after_its_own() -> None:
    own = "udp://t.example:80/a"
    assert torrents.every_tracker([]) == list(torrents.PUBLIC_TRACKERS)
    assert torrents.every_tracker([own, " ", own]) == [own, *torrents.PUBLIC_TRACKERS]
    # One of the public ones, named by the way itself, is asked once, in the way's place.
    third = torrents.PUBLIC_TRACKERS[2]
    given = torrents.every_tracker([third, own])
    assert given[:2] == [third, own] and len(given) == len(torrents.PUBLIC_TRACKERS) + 1


@pytest.mark.parametrize("named", [[], ["udp://t.example:80/a"]])
def test_playing_asks_the_trackers_the_figure_came_from(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, named: list[str]
) -> None:
    """The figure beside a way came from the public trackers, but Play joined with only those
    the way named, usually none, and found nobody (the owner, 2026-12-21: "163? seeds")."""
    session = StandInSession()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    player = torrents.Player(tmp_path)
    try:
        player.play(HASH, 0, named)
        (params,) = session.added
        assert list(params.trackers) == [*named, *torrents.PUBLIC_TRACKERS]  # type: ignore[attr-defined]
    finally:
        player.stop()


def test_the_film_is_the_file_named_or_else_the_biggest_video() -> None:
    files = [("Film/sample.mkv", 10), ("Film/film.mkv", 900), ("Film/extras.zip", 5000),
             ("Film/poster.jpg", 1)]  # fmt: skip
    assert torrents.choose_file(files, 0) == 0  # the add-on said which
    assert torrents.choose_file(files, None) == 1
    assert torrents.choose_file(files, 99) == 1  # a number that isn't a file: as if none
    # A film in an older or rarer kind of file is still a film (2026-11-18).
    for ending in ("rmvb", "vob", "ogv", "3gp", "divx", "MTS"):
        assert torrents.choose_file([("a.nfo", 9), (f"Film/film.{ending}", 5)], None) == 1
    with pytest.raises(torrents.TorrentError):
        torrents.choose_file([], None)


def test_a_torrent_whose_film_isnt_a_video_is_refused() -> None:
    """2026-11-18: two torrents with a film's name held only a program (a 1.3 and a 1.9 GB
    `.exe`). With no video in them, the biggest file was taken for the film, and fetched."""

    def refused(files: list[tuple[str, int]], wanted: int | None = None) -> str:
        with pytest.raises(torrents.TorrentError) as caught:
            torrents.choose_file(files, wanted)
        return caught.value.message

    assert refused([("A Film 2026 1080p/A Film 2026 1080p.exe", 1_900_000_000)]) == (
        "That isn't a film: it's a program (.exe), so it wasn't downloaded."
    )
    # No video in it at all: the biggest file isn't taken for one any more.
    assert refused([("a.bin", 1), ("b.zip", 2)]) == (
        "That isn't a film: it's a compressed folder (.zip), so it wasn't downloaded."
    )
    assert refused([("Film/film.en.srt", 90), ("Film/film.fr.srt", 80)]).startswith(
        "That isn't a film: it's subtitles (.srt)"
    )
    assert "a disc image (.iso)" in refused([("Film.iso", 7_000_000_000)])
    # The file a way names is taken at its word only if it's a video too.
    assert "a document (.nfo)" in refused([("Film/film.mkv", 900), ("Film/film.nfo", 1)], 1)
    # A name made to look like a film's is still what its last ending says.
    assert "a program (.exe)" in refused([("Film.mkv.exe", 5), ("readme.txt", 1)])
    # Only the file's own name is read, never a folder it's in.
    assert torrents.not_a_film("Film.2026/README") == (
        "That isn't a film: it's a file that doesn't say what it is, so it wasn't downloaded."
    )
    assert torrents.not_a_film("Film/film.xyz") == (
        "That isn't a film: it's a .xyz file, so it wasn't downloaded."
    )
    # An ending is the torrent's own words: only a few plain letters and digits are repeated.
    for odd in ("Film.фильм", "Film.a\r\nb", "Film.averyveryverylongending"):
        assert "doesn't say what it is" in torrents.not_a_film(odd)


@pytest.mark.parametrize(
    ("header", "wanted"),
    [
        (None, (0, 999)),
        ("bytes=0-99", (0, 99)),
        ("bytes=500-", (500, 999)),
        ("bytes=990-5000", (990, 999)),  # past the end: up to the end
        ("bytes=-100", (900, 999)),  # the last hundred
        ("bytes=-5000", (0, 999)),
        ("bytes=1000-", None),  # starts past the end
        ("bytes=50-10", None),
        ("bytes=-0", None),
        ("bytes=-", None),
        ("lines=0-5", None),
    ],
)
def test_the_range_a_player_asks_for(header: str | None, wanted: tuple[int, int] | None) -> None:
    assert torrents.parse_range(header, 1000) == wanted


def test_what_kind_of_file_the_player_is_told() -> None:
    assert torrents.content_type("Film.MKV") == "video/x-matroska"
    assert torrents.content_type("film.mp4") == "video/mp4"
    assert torrents.content_type("film") == "application/octet-stream"


class StandIn:
    """A film whose bytes are all here, except from `missing` on."""

    name = "film.mp4"

    def __init__(self, data: bytes, missing: int | None = None) -> None:
        self.data, self.size, self.missing = data, len(data), missing
        self.asked: list[tuple[int, int]] = []

    def read(self, offset: int, length: int) -> bytes | None:
        self.asked.append((offset, length))
        if self.missing is not None and offset >= self.missing:
            return None
        end = offset + length if self.missing is None else min(offset + length, self.missing)
        return self.data[offset:end]


def ask(film: StandIn, headers: dict[str, str], method: str = "GET") -> tuple[int, dict, bytes]:
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: object) -> None:
            pass

        def do_GET(self) -> None:
            torrents.serve(self, film)

        def do_HEAD(self) -> None:
            torrents.serve(self, film, head=True)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        connection = http.client.HTTPConnection("127.0.0.1", server.server_address[1], timeout=10)
        connection.request(method, "/film", headers=headers)
        response = connection.getresponse()
        try:
            body = response.read()
        except http.client.IncompleteRead as cut:
            body = cut.partial
        return response.status, dict(response.getheaders()), body
    finally:
        server.shutdown()
        server.server_close()


def test_the_whole_film_and_a_range_of_it() -> None:
    data = bytes(range(256)) * 4000  # about a megabyte: several chunks
    status, headers, body = ask(StandIn(data), {})
    assert (status, body) == (200, data)
    assert headers["Accept-Ranges"] == "bytes" and headers["Content-Type"] == "video/mp4"

    status, headers, body = ask(StandIn(data), {"Range": "bytes=1000-300999"})
    assert (status, body) == (206, data[1000:301000])
    assert headers["Content-Range"] == f"bytes 1000-300999/{len(data)}"
    assert headers["Content-Length"] == "300000"

    status, headers, body = ask(StandIn(data), {"Range": "bytes=0-9"}, method="HEAD")
    assert (status, body, headers["Content-Length"]) == (206, b"", "10")


def test_a_range_that_cant_be_met_is_refused() -> None:
    status, headers, _ = ask(StandIn(b"x" * 100), {"Range": "bytes=500-"})
    assert status == 416 and headers["Content-Range"] == "bytes */100"


def test_a_film_that_stops_arriving_ends_the_answer_where_it_got_to() -> None:
    film = StandIn(b"y" * 1000, missing=400)
    status, _, body = ask(film, {"Range": "bytes=0-999"})
    assert status == 206 and body == b"y" * 400  # what came; the player asks again


def test_each_answer_says_its_connection_closes_and_closes_it() -> None:
    """The film player's FFmpeg asks its next question on the same connection when it has
    read an answer to the end and wasn't told the connection closes. It was never told,
    and the connection was always closed: after reading a film's last bytes, the next
    question met a closed connection and the film stopped for good (2026-10-18: the
    owner's films that froze when the sound track was changed)."""
    data = bytes(range(256)) * 40

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"  # as the engine's own server

        def log_message(self, format: str, *args: object) -> None:
            pass

        def do_GET(self) -> None:
            torrents.serve(self, StandIn(data))

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        with socket.create_connection(server.server_address, timeout=10) as connection:
            # A player that asks for the film's last bytes, as FFmpeg does, then asks again.
            question = "GET /film HTTP/1.1\r\nHost: x\r\nRange: bytes={}\r\n\r\n"
            connection.sendall(question.format(f"{len(data) - 10}-").encode())
            heard = b""
            while chunk := connection.recv(65536):
                heard += chunk
            head, _, body = heard.partition(b"\r\n\r\n")
            assert b"\r\nConnection: close" in head
            assert body == data[-10:]  # and then the connection was closed: recv gave b""
    finally:
        server.shutdown()
        server.server_close()


class HandleOfBoth:
    """A torrent made both ways (v1 and v2), joined by its v1 id: libtorrent's own
    `info_hash()` gives the v2 id cut short."""

    class Hashes:
        v1 = "6d6a54f111139ede2060fd7aee9d2376fd2ccc24"

        def has_v1(self) -> bool:
            return True

    def info_hashes(self) -> HandleOfBoth.Hashes:
        return self.Hashes()

    def info_hash(self) -> str:
        return "1c91661348d82c09fd56b36c471bb5d50676e8d0"


def test_a_torrent_is_known_by_the_v1_id_it_was_joined_by() -> None:
    """What libtorrent says back about a torrent made both ways is matched to the film
    by its v1 id, as it was joined: by `info_hash()` it never was, and such a film never
    played (found 2026-10-18)."""
    assert torrents._v1(HandleOfBoth()) == HandleOfBoth.Hashes.v1


# ---- a joined torrent, with a stand-in for libtorrent (2026-10-14) -------------------------
#
# Two faults the owner met with a series played from one torrent: the picture broke up
# while an episode was arriving, and "play next" played the same episode again.

PIECE = 128
FILES = [("Show/E1.mkv", 300), ("Show/E2.mkv", 500), ("Show/E3.mkv", 40)]
WHOLE = bytes(i % 251 for i in range(sum(size for _, size in FILES)))


class StandInFiles:
    def num_files(self) -> int:
        return len(FILES)

    def file_path(self, index: int) -> str:
        return FILES[index][0]

    def file_size(self, index: int) -> int:
        return FILES[index][1]

    def file_offset(self, index: int) -> int:
        return sum(size for _, size in FILES[:index])


class StandInInfo:
    def files(self) -> StandInFiles:
        return StandInFiles()

    def piece_length(self) -> int:
        return PIECE


class StandInHandle:
    """libtorrent's handle for one torrent: every piece is here, and none is on the disk."""

    def __init__(self) -> None:
        self.joined: torrents._Joined | None = None
        self.priorities: list[int] = []
        self.raised: list[tuple[int, int]] = []
        self.asked: list[int] = []
        self.broken: set[int] = set()
        # What it was told, in order: ("files", priorities), ("deadline", piece, ms,
        # whether the file priorities had taken hold by then), ("clear",).
        self.told: list[tuple] = []
        self.taking_hold = 0  # how many more looks before new file priorities hold
        self.missing: set[int] = set()  # pieces not here
        self.held = True  # the file priorities asked for last have taken hold

    def is_valid(self) -> bool:
        return True

    def torrent_file(self) -> StandInInfo:
        return StandInInfo()

    def prioritize_files(self, priorities: list[int]) -> None:
        self.priorities = priorities
        self.held = False
        self.told.append(("files", list(priorities)))

    def get_file_priorities(self) -> list[int]:
        # As libtorrent does, the new priorities hold a moment after they're asked for.
        if self.taking_hold > 0:
            self.taking_hold -= 1
            return [4] * len(FILES)
        self.held = True
        return list(self.priorities)

    def file_priority(self, index: int, priority: int) -> None:
        self.raised.append((index, priority))
        if self.priorities:
            self.priorities[index] = priority

    def clear_piece_deadlines(self) -> None:
        self.told.append(("clear",))

    def set_piece_deadline(self, piece: int, deadline: int) -> None:
        self.told.append(("deadline", piece, deadline, self.held))

    def have_piece(self, piece: int) -> bool:
        return piece not in self.missing

    def read_piece(self, piece: int) -> None:
        self.asked.append(piece)
        data = None if piece in self.broken else WHOLE[piece * PIECE : (piece + 1) * PIECE]
        assert self.joined is not None
        threading.Thread(target=self.joined.piece_arrived, args=(piece, data)).start()


def joined_for(tmp_path: Path, index: int | None) -> tuple[torrents._Joined, StandInHandle]:
    handle = StandInHandle()
    joined = torrents._Joined(handle, HASH, index, tmp_path)
    joined.through_libtorrent = True
    handle.joined = joined
    assert joined.ready(1)
    return joined, handle


def all_of(film: torrents.Film) -> bytes:
    got = b""
    while len(got) < film.size:
        part = film.read(len(got), 1000)
        assert part
        got += part
    return got


def test_a_films_bytes_are_asked_of_libtorrent_not_read_from_its_file(tmp_path: Path) -> None:
    joined, handle = joined_for(tmp_path, 1)
    # Nothing is on the disk at all: every byte comes as libtorrent holds it.
    assert not (tmp_path / "Show").exists()
    assert (joined.name, joined.size, handle.priorities) == ("E2.mkv", 500, [0, F, 0])
    # A read never runs past the end of the piece it starts in.
    first = joined.read(0, 1000)
    assert first == WHOLE[300:384]  # the file starts 300 bytes in: 84 bytes to the piece's end
    assert all_of(joined) == WHOLE[300:800]
    # Each piece was asked for once, however many reads it took.
    assert sorted(handle.asked) == [2, 3, 4, 5, 6] and len(handle.asked) == 5


def test_a_piece_that_cant_be_handed_over_ends_the_read(tmp_path: Path) -> None:
    joined, handle = joined_for(tmp_path, 0)
    handle.broken = {1}
    assert joined.read(0, 1000) == WHOLE[0:128]
    assert joined.read(128, 1000) is None  # the player asks again; nothing wrong is given
    handle.broken = set()
    assert joined.read(128, 1000) == WHOLE[128:256]


# ---- a piece slow to be handed over is asked for again (2026-12-17) ----------------------
#
# Given up after 30 s, the player's answer was cut short; the fifth cut short made the player
# take the episode for ended there, and nine minutes later it stopped dead at that piece.


def slow(handle: StandInHandle, quiet: int, only: set[int] | None = None) -> None:
    """The first `quiet` asks for a piece (of `only`, or any) go unanswered, as libtorrent's
    with a disk at its limit."""
    answer = handle.read_piece

    def read_piece(piece: int) -> None:
        nonlocal quiet
        if quiet > 0 and (only is None or piece in only):
            quiet -= 1
            handle.asked.append(piece)
            return
        answer(piece)

    handle.read_piece = read_piece  # type: ignore[method-assign]


def test_a_piece_slow_to_be_handed_over_is_asked_for_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(torrents, "READ_WAIT_S", 0.2)
    joined, handle = joined_for(tmp_path, 0)
    slow(handle, 2)
    assert joined.read(0, 1000) == WHOLE[0:128]
    assert handle.asked == [0, 0, 0]


def test_a_piece_never_handed_over_is_given_up_in_the_end(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(torrents, "READ_WAIT_S", 0.2)
    monkeypatch.setattr(torrents, "HANDOVER_MOST_S", 0.5)
    joined, handle = joined_for(tmp_path, 0)
    slow(handle, 99)
    began = time.monotonic()
    assert joined.read(0, 1000) is None  # the player asks again
    assert 0.5 <= time.monotonic() - began < 2
    assert not joined._asked  # and its next question asks afresh


def test_waiting_for_a_piece_to_arrive_counts_towards_the_wait(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Both waits together stay under the player's own 180 s, or its own giving up counts too.
    monkeypatch.setattr(torrents, "READ_WAIT_S", 10.0)
    monkeypatch.setattr(torrents, "HANDOVER_MOST_S", 1.0)
    joined, handle = joined_for(tmp_path, 0)
    slow(handle, 99)
    handle.missing = {0}
    threading.Timer(0.8, handle.missing.clear).start()  # it arrives, and isn't handed over
    began = time.monotonic()
    assert joined.read(0, 1000) is None
    assert 1.0 <= time.monotonic() - began < 1.75  # not 0.8 and then 1.0 more


# ---- a piece that comes back wrong is never given as the film (2026-12-22) ----------------
#
# libtorrent has a piece before it's written; one that then can't be is read back as zeros,
# with no error. (Its answers come through `handed_over`, as from its alerts.)


class StandInUnwritten(StandInHandle):
    """The first `blank` times a piece is asked for, it comes back as zeros; with `drops`,
    libtorrent then finds it hasn't got it, and has it again a moment later."""

    def __init__(self, blank: int, *, drops: bool = False) -> None:
        super().__init__()
        self.blank, self.drops = blank, drops

    def torrent_file(self) -> StandInInfo:
        return StandInWhole()

    def read_piece(self, piece: int) -> None:
        self.asked.append(piece)
        data = WHOLE[piece * PIECE : (piece + 1) * PIECE]
        if self.blank > 0:
            self.blank -= 1
            data = bytes(len(data))
            if self.drops:
                self.missing.add(piece)
                threading.Timer(0.3, self.missing.discard, (piece,)).start()
        assert self.joined is not None
        threading.Thread(target=self.joined.handed_over, args=(piece, data)).start()


def unwritten(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, blank: int, *, drops: bool = False
) -> tuple[torrents._Joined, StandInUnwritten]:
    monkeypatch.setattr(torrents, "WRONG_AGAIN_S", 0.05)
    handle = StandInUnwritten(blank, drops=drops)
    joined = torrents._Joined(handle, HASH, 0, tmp_path)
    joined.through_libtorrent = True
    handle.joined = joined
    assert joined.ready(1)
    return joined, handle


@pytest.mark.parametrize("drops", [False, True])
def test_a_piece_that_comes_back_blank_is_waited_for_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, drops: bool
) -> None:
    joined, handle = unwritten(tmp_path, monkeypatch, 2, drops=drops)
    assert joined.read(0, 1000) == WHOLE[0:128]  # never the zeros, and never cut short
    assert handle.asked == [0, 0, 0]
    assert not joined._wrong


def test_a_piece_thats_wrong_on_the_disk_doesnt_stop_the_film(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    joined, handle = unwritten(tmp_path, monkeypatch, 999)
    assert joined.read(0, 1000) == bytes(128)  # what's there, as it always was
    assert len(handle.asked) == torrents.WRONG_TRIES


def test_nothing_to_tell_a_piece_by_is_no_reason_to_refuse_it(tmp_path: Path) -> None:
    joined, _ = joined_for(tmp_path, 0)  # (its details have no fingerprints)
    joined.handed_over(0, b"anything")
    assert joined._pieces[0] == b"anything" and not joined._wrong


def test_only_the_question_that_asked_asks_again(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Two questions waiting on one piece: the disk, at its limit, isn't asked twice as often.
    # (Who asked is looked at, not how often in a set time: a busy computer asks less often.)
    monkeypatch.setattr(torrents, "READ_WAIT_S", 0.2)
    joined, handle = joined_for(tmp_path, 0)
    slow(handle, 4)
    askers: list[int] = []
    ask = handle.read_piece

    def read_piece(piece: int) -> None:
        askers.append(threading.get_ident())
        ask(piece)

    handle.read_piece = read_piece  # type: ignore[method-assign]
    got: list[bytes | None] = []
    readers = [
        threading.Thread(target=lambda at=at: got.append(joined.read(at, 10))) for at in (0, 50)
    ]
    for reader in readers:
        reader.start()
    for reader in readers:
        reader.join(30)
    assert sorted(got) == sorted([WHOLE[0:10], WHOLE[50:60]])
    assert handle.asked == [0] * 5  # unanswered four times
    assert len(set(askers)) == 1  # and asked by one of the two, every time


def test_a_question_the_player_has_left_isnt_waited_on(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(torrents, "READ_WAIT_S", 0.2)
    joined, handle = joined_for(tmp_path, 1)
    slow(handle, 99, only={4})
    left = joined.film(None)
    assert left is not None
    got: list[bytes | None] = []
    waiting = threading.Thread(target=lambda: got.append(left.read(4 * PIECE - 300, 1000)))
    waiting.start()
    time.sleep(0.3)
    newer = joined.film(None)  # the player has jumped back
    assert newer is not None and newer.read(3 * PIECE - 300, 1000) == WHOLE[3 * PIECE : 4 * PIECE]
    waiting.join(2)
    assert got == [None] and not waiting.is_alive()


def test_only_the_pieces_just_read_are_kept_in_memory(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(torrents, "PIECES_KEPT", 3 * PIECE)
    joined, handle = joined_for(tmp_path, 1)
    all_of(joined)
    assert len(joined._pieces) == 3 and list(joined._pieces) == [4, 5, 6]


# ---- a film that has all arrived is read from its file (2026-11-17) ----------------------
#
# The owner: "all the film is there. but its stuck". Asked of libtorrent a piece at a time, a
# film that had all arrived still waited on everything else libtorrent did with the disk.


class StandInHashes(StandInInfo):
    """The torrent's details, with each piece's size and fingerprint as libtorrent gives them."""

    def piece_size(self, piece: int) -> int:
        return len(WHOLE[piece * PIECE : (piece + 1) * PIECE])

    def hash_for_piece(self, piece: int) -> bytes:
        if not 0 <= piece * PIECE < len(WHOLE):
            raise IndexError("piece index out of range")
        return hashlib.sha1(WHOLE[piece * PIECE : (piece + 1) * PIECE]).digest()


class StandInWhole(StandInHashes):
    """And it says it has the older kind of fingerprint, as `handed_over` asks."""

    def info_hashes(self) -> StandInWhole:
        return self

    def has_v1(self) -> bool:
        return True


class StandInArrived(StandInHandle):
    """libtorrent's handle for a torrent of which the files `arrived` (by number) are all here."""

    def __init__(self, arrived: set[int]) -> None:
        super().__init__()
        self.arrived = arrived
        self.looked = 0  # how often it was asked how much of each file is here

    def torrent_file(self) -> StandInHashes:
        return StandInHashes()

    def file_progress(self) -> list[int]:
        self.looked += 1
        return [size if i in self.arrived else size // 2 for i, (_, size) in enumerate(FILES)]


def arrived_for(
    tmp_path: Path, index: int, arrived: set[int], on_disk: bytes = WHOLE
) -> tuple[torrents._Joined, StandInArrived]:
    """The torrent joined for its file `index`, its files holding `on_disk` on the disk."""
    for i, (name, size) in enumerate(FILES):
        path = tmp_path / name
        path.parent.mkdir(parents=True, exist_ok=True)
        start = sum(each for _, each in FILES[:i])
        path.write_bytes(on_disk[start : start + size])
    handle = StandInArrived(arrived)
    joined = torrents._Joined(handle, HASH, index, tmp_path)
    joined.through_libtorrent, handle.joined = True, joined
    assert joined.ready(1)
    return joined, handle


def test_a_film_that_has_all_arrived_is_read_from_its_file(tmp_path: Path) -> None:
    joined, handle = arrived_for(tmp_path, 1, {1})
    handle.told.clear()
    assert all_of(joined) == WHOLE[300:800]
    # The second episode is pieces 2 to 6. Its first and last share bytes with the files
    # beside it, which may never have been fetched: those two are libtorrent's to give. The
    # three wholly inside it are read from its file.
    assert sorted(handle.asked) == [2, 6]
    # And nothing is asked for first any more: it's all here.
    assert not [told for told in handle.told if told[0] == "deadline"]


def test_a_piece_on_the_disk_that_isnt_the_torrents_own_is_asked_of_libtorrent(
    tmp_path: Path,
) -> None:
    # The last of what arrived may not be written yet: libtorrent writes it a moment later.
    stale = bytearray(WHOLE)
    stale[4 * PIECE + 10] ^= 0xFF  # one byte of piece 4 isn't what the film holds there
    joined, handle = arrived_for(tmp_path, 1, {1}, bytes(stale))
    assert all_of(joined) == WHOLE[300:800]
    assert sorted(handle.asked) == [2, 4, 6]


def test_a_film_still_arriving_is_never_read_from_its_file(tmp_path: Path) -> None:
    # Not even where its file holds the right bytes already (2026-10-14: a piece libtorrent
    # has may not be written yet, and the film broke into pink and purple).
    joined, handle = arrived_for(tmp_path, 1, {0, 2})
    assert all_of(joined) == WHOLE[300:800]
    assert sorted(handle.asked) == [2, 3, 4, 5, 6]
    assert handle.looked == 1  # how much is here is asked once a second at most


def test_a_film_is_read_from_its_file_from_when_it_has_all_arrived(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(torrents, "ARRIVED_LOOK_S", 0.0)
    joined, handle = arrived_for(tmp_path, 1, set())
    assert joined.read(3 * PIECE - 300, 1000) == WHOLE[3 * PIECE : 4 * PIECE]  # arriving
    handle.arrived.add(1)
    assert joined.read(4 * PIECE - 300, 1000) == WHOLE[4 * PIECE : 5 * PIECE]  # all here
    assert handle.asked == [3]


def test_a_film_that_arrives_while_a_piece_is_awaited_is_read_from_its_file(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # 2026-12-17: the episode had all arrived while the player waited on libtorrent for a piece.
    monkeypatch.setattr(torrents, "READ_WAIT_S", 0.2)
    monkeypatch.setattr(torrents, "ARRIVED_LOOK_S", 0.0)
    joined, handle = arrived_for(tmp_path, 1, set())
    slow(handle, 99)
    got: list[bytes | None] = []
    waiting = threading.Thread(target=lambda: got.append(joined.read(4 * PIECE - 300, 1000)))
    waiting.start()
    time.sleep(0.1)
    handle.arrived.add(1)
    waiting.join(2)
    assert got == [WHOLE[4 * PIECE : 5 * PIECE]] and handle.asked == [4]


def test_another_file_of_the_torrent_is_read_from_its_file_once_its_all_here(
    tmp_path: Path,
) -> None:
    joined, handle = arrived_for(tmp_path, 1, {0})
    joined.keep_name = "Show S01E02"  # the second episode is being kept, still arriving
    first = joined.film(0)  # and the first is played beside it: it's all here
    assert first is not None and all_of(first) == WHOLE[0:300]
    assert handle.asked == [2]  # its last piece is the second episode's too


def test_the_next_episode_of_a_season_in_one_torrent_is_the_next_episode(tmp_path: Path) -> None:
    joined, handle = joined_for(tmp_path, 0)
    assert joined.name == "E1.mkv"
    joined.turn_to(1)
    assert joined.ready(1)
    # The torrent is the second episode's now: it alone is fetched.
    assert (joined.name, joined.size, handle.priorities) == ("E2.mkv", 500, [0, F, 0])
    assert all_of(joined) == WHOLE[300:800]
    # Asked for the one it's on already, or for none in particular: nothing changes.
    joined.turn_to(1)
    joined.turn_to(None)
    assert joined.path is not None and joined.name == "E2.mkv"


def test_an_episode_played_while_another_is_kept_is_fetched_beside_it(tmp_path: Path) -> None:
    joined, handle = joined_for(tmp_path, 0)
    joined.keep_name = "Show S01E01"  # the owner clicked Download on the first episode
    joined.turn_to(1)
    assert joined.name == "E1.mkv"  # what's being kept is still this torrent's film
    second = joined.film(1)
    assert second is not None and (second.name, second.size) == ("E2.mkv", 500)
    assert all_of(second) == WHOLE[300:800]
    assert handle.raised == [(1, F)]  # fetched as well, with the first still wanted
    # Then a third: the second isn't fetched any more.
    third = joined.film(2)
    assert third is not None and all_of(third) == WHOLE[800:840]
    assert handle.raised == [(1, F), (1, 0), (2, F)]
    # The film itself, by its own number or by none; and no such file.
    for own in (joined.film(0), joined.film(None)):
        assert own is not None and all_of(own) == WHOLE[0:300]
    assert joined.film(9) is None


def test_a_part_way_player_keeps_its_file_when_the_torrent_turns(tmp_path: Path) -> None:
    joined, handle = joined_for(tmp_path, 0)
    watching = joined.film(None)
    assert watching is not None
    start = watching.read(0, 1000)
    joined.turn_to(1)
    assert joined.ready(1)
    # The old player's next read is still the first episode's, not the second's.
    assert start == WHOLE[0:128] and watching.read(128, 1000) == WHOLE[128:256]


def test_a_films_start_and_end_are_asked_for_first_once_its_priorities_hold(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # (2026-10-17) libtorrent changes file priorities a moment after it's asked to, and
    # gives every piece its file's priority again as it does: a piece asked for first
    # before that moment was one among all the rest after it. The owner's next episode
    # didn't start until 98% of it was here.
    monkeypatch.setattr(torrents, "START_BYTES", PIECE)  # two pieces, the least
    monkeypatch.setattr(torrents, "END_BYTES", PIECE)  # one
    handle = StandInHandle()
    handle.taking_hold = 5  # the new priorities hold only on the sixth look
    joined = torrents._Joined(handle, HASH, 1, tmp_path)
    joined.through_libtorrent, handle.joined = True, joined
    assert joined.ready(1)
    assert handle.told[:2] == [("clear",), ("files", [0, F, 0])]
    deadlines = [t for t in handle.told if t[0] == "deadline"]
    # The second episode is pieces 2 to 6: its first two, then its last, in that order.
    assert [d[1] for d in deadlines] == [2, 3, 6]
    assert [d[2] for d in deadlines] == sorted(d[2] for d in deadlines)
    assert all(d[3] for d in deadlines)  # each only once the file priorities held


def test_the_next_episode_is_asked_for_from_its_start_and_the_one_before_isnt(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(torrents, "START_BYTES", PIECE)
    monkeypatch.setattr(torrents, "END_BYTES", PIECE)
    joined, handle = joined_for(tmp_path, 0)
    before = joined.film(None)  # the first episode, as its player goes on reading it
    assert before is not None
    handle.told.clear()
    handle.taking_hold = 3
    joined.turn_to(1)  # Next Episode, in the same torrent
    assert joined.ready(1)
    # What was asked for first of the episode before isn't any more; only the next one
    # is fetched, its start and end first, once that has taken hold.
    assert handle.told[:2] == [("clear",), ("files", [0, F, 0])]
    deadlines = [t for t in handle.told if t[0] == "deadline"]
    assert [d[1] for d in deadlines] == [2, 3, 6] and all(d[3] for d in deadlines)
    # The first episode's player, still reading: what's here it's given, but nothing of
    # it is asked for, and it doesn't wait for what isn't here.
    handle.told.clear()
    assert before.read(0, 1000) == WHOLE[0:128]
    handle.missing = {1}
    started = time.monotonic()
    assert before.read(128, 1000) is None and time.monotonic() - started < 1
    assert not [t for t in handle.told if t[0] == "deadline"]


def test_what_the_player_reads_next_is_asked_for_first_and_again_while_it_waits(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(torrents, "NUDGE_S", 0.1)
    joined, handle = joined_for(tmp_path, 1)
    handle.missing = {4}
    handle.told.clear()

    def arrives() -> None:
        time.sleep(0.6)
        handle.missing = set()

    threading.Thread(target=arrives).start()
    # Byte 212 of the second episode is in piece 4 (the episode starts 300 bytes in).
    assert joined.read(212, 10) == WHOLE[512:522]
    asked = [t[1] for t in handle.told if t[0] == "deadline"]
    assert asked[:3] == [4, 5, 6]  # what's just ahead, the next first
    assert asked.count(4) >= 3  # and the piece it waited for, again and again


# ---- a piece held up by a sharer sending almost nothing (2026-12-20) ----------------------


def far(n: int) -> str:
    """A sharer's address on the internet, made up while the test runs (no address is ever
    written in the repository)."""
    return ".".join(str(part) for part in (11, 22, 33, n))


def sharer(n: int, speed: int, *, has: bool = True, seed: bool = False) -> SimpleNamespace:
    """libtorrent's `peer_info` for one sharer. Whether it's a seed is in its flags: its own
    `seed` is the flag's number, the same for every sharer (as in libtorrent)."""
    import libtorrent as lt

    flags = int(lt.peer_info.seed) if seed else 0
    return SimpleNamespace(
        ip=(far(n), 6881), down_speed=speed, flags=flags, seed=int(lt.peer_info.seed),
        pieces=[has] * 8,
    )  # fmt: skip


def holding_up(joined: torrents._Joined, handle: StandInHandle, piece: int) -> list[list[str]]:
    """Piece `piece` has a block asked of sharer 1 and one of sharer 2: what's let go."""
    asked = torrents.BLOCK_ASKED
    queue = [
        {"piece_index": piece, "blocks": [
            {"state": 3, "peer": (far(9), 6881)},
            {"state": asked, "peer": (far(1), 6881)},
            {"state": asked, "peer": (far(2), 6881)},
        ]},
        {"piece_index": piece + 1, "blocks": [{"state": asked, "peer": (far(3), 6881)}]},
    ]  # fmt: skip
    handle.get_download_queue = lambda: queue  # type: ignore[attr-defined]
    let_go: list[list[str]] = []
    joined.let_go = let_go.append
    return let_go


def test_a_sharer_sending_almost_nothing_of_a_waited_for_piece_is_let_go(
    tmp_path: Path,
) -> None:
    """libtorrent asks for a film's first blocks before it knows who's quick, and never asks
    again elsewhere while every quick sharer is busy: one block held by a seed sending 0 to
    4 kB/s kept a film from starting until all of it had arrived (93 s at film pace)."""
    joined, handle = joined_for(tmp_path, None)
    let_go = holding_up(joined, handle, 2)
    slow, quick = 2000, 400_000
    others = [sharer(n, quick) for n in (4, 5)] + [sharer(6, quick, has=False, seed=True)]
    handle.get_peer_info = lambda: [sharer(1, slow), sharer(2, quick), *others]  # type: ignore[attr-defined]
    joined._free_stuck(2)
    assert let_go == [[far(1)]]  # the slow one; never the quick one, nor piece 3's

    # Only while enough others that have the piece send faster: two aren't (the third has
    # nothing of it, and isn't a seed: a film shared by a slow few still waits on them).
    let_go.clear()
    others[2] = sharer(6, quick, has=False)
    joined._free_stuck(2)
    assert let_go == []

    # Nor while the quick ones haven't the piece: the slow one may be the only one that has.
    handle.get_peer_info = lambda: [  # type: ignore[attr-defined]
        sharer(1, slow, seed=True), sharer(2, quick),
        *[sharer(n, quick, has=False) for n in (4, 5, 6, 7)],
    ]  # fmt: skip
    joined._free_stuck(2)
    assert let_go == []
    handle.get_peer_info = lambda: [sharer(1, slow), sharer(2, quick), *others]  # type: ignore[attr-defined]

    # Never a sharer nearby (a device at home, or this computer), however slow.
    others[2] = sharer(6, quick, seed=True)
    near = sharer(1, 0, seed=True)
    near.ip = ("127.0.0.1", 6881)
    queue = handle.get_download_queue()  # type: ignore[attr-defined]
    queue[0]["blocks"][1]["peer"] = ("127.0.0.1", 6881)
    handle.get_peer_info = lambda: [near, sharer(2, quick), *others]  # type: ignore[attr-defined]
    joined._free_stuck(2)
    assert let_go == []


def test_a_read_held_up_lets_go_of_who_holds_it_up(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(torrents, "NUDGE_S", 0.1)
    monkeypatch.setattr(torrents, "STUCK_S", 0.2)
    joined, handle = joined_for(tmp_path, 0)  # the first episode: from piece 0
    let_go = holding_up(joined, handle, 1)
    quick = [sharer(n, 400_000, seed=True) for n in (4, 5, 6)]
    handle.get_peer_info = lambda: [sharer(1, 0), sharer(2, 0), *quick]  # type: ignore[attr-defined]
    handle.missing = {1}
    threading.Timer(0.5, handle.missing.clear).start()
    assert joined.read(PIECE, 10) == WHOLE[PIECE : PIECE + 10]
    assert let_go and let_go[0] == [far(1), far(2)]

    # A piece that comes within `STUCK_S` lets go of nobody.
    let_go.clear()
    monkeypatch.setattr(torrents, "STUCK_S", 5)
    handle.missing = {1}
    threading.Timer(0.3, handle.missing.clear).start()
    assert joined.read(PIECE, 10) == WHOLE[PIECE : PIECE + 10]
    assert let_go == []


def test_what_comes_after_is_wanted_sooner_than_the_rest_and_moves_on_as_its_read(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # So the film arrives roughly in order from where it's played, not from all over.
    monkeypatch.setattr(torrents, "NEXT_BYTES", PIECE)  # two pieces with a deadline
    monkeypatch.setattr(torrents, "SOON_BYTES", PIECE)  # then one sooner than the rest
    monkeypatch.setattr(torrents, "LATER_BYTES", PIECE)  # and one a little sooner
    monkeypatch.setattr(torrents, "STEP_BYTES", 2 * PIECE)
    monkeypatch.setattr(torrents, "END_BYTES", PIECE)  # the end is asked for apart
    joined, handle = joined_for(tmp_path, 1)  # the second episode: pieces 2 to 6
    ordered: list[list[tuple[int, int]]] = []
    handle.prioritize_pieces = ordered.append  # type: ignore[attr-defined]
    joined.read(0, 10)  # piece 2: 2 and 3 first, then 4 sooner, then 5; never 6, the end
    assert ordered == [[(4, torrents.SOON_PRIORITY), (5, torrents.LATER_PRIORITY)]]
    joined.read(84, 10)  # piece 3, within the step: nothing more is moved
    assert len(ordered) == 1
    handle.told.clear()
    joined.read(212, 10)  # piece 4, a step on: 4 and 5 first, and nothing between them
    assert [t[1] for t in handle.told if t[0] == "deadline"] == [4, 5]
    assert len(ordered) == 1  # and the end (asked for apart): nothing more moved
    joined.read(0, 10)  # back to the start (the player went back): from there again
    assert ordered[-1] == ordered[0] and len(ordered) == 2


def test_a_jump_lets_go_of_the_place_left_and_of_its_question(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Skipping on in a film still arriving waited on the place just left (2026-12-01, the
    owner's "stuck for about 5 seconds when skipping time"): its deadlines and the bands after
    it stayed, and the question the player had left there asked for it again every two
    seconds for up to two minutes. Now the newest question is the one asked for."""
    monkeypatch.setattr(torrents, "NUDGE_S", 0.1)
    monkeypatch.setattr(torrents, "NEXT_BYTES", PIECE)  # two pieces with a deadline
    monkeypatch.setattr(torrents, "SOON_BYTES", PIECE)  # then one sooner than the rest
    monkeypatch.setattr(torrents, "LATER_BYTES", PIECE)  # and one a little sooner
    monkeypatch.setattr(torrents, "END_BYTES", PIECE)
    monkeypatch.setattr(torrents, "JUMP_BYTES", PIECE)  # more than two pieces on is a jump
    joined, handle = joined_for(tmp_path, 1)  # the second episode: pieces 2 to 6
    ordered: list[list[tuple[int, int]]] = []
    handle.prioritize_pieces = ordered.append  # type: ignore[attr-defined]
    handle.told.clear()

    # The player's first question, from the episode's start, waits for piece 2.
    left = joined.film(1)
    assert left is not None
    handle.missing = {2}
    got: list[bytes | None] = []
    waiting = threading.Thread(target=lambda: got.append(left.read(0, 10)))
    waiting.start()
    time.sleep(0.35)
    assert [t[1] for t in handle.told if t[0] == "deadline"].count(2) >= 2  # asked again
    assert ordered == [[(4, torrents.SOON_PRIORITY), (5, torrents.LATER_PRIORITY)]]

    # It jumps on, to piece 5 (byte 340 of the episode): a new question.
    handle.told.clear()
    there = joined.film(1)
    assert there is not None
    assert there.read(340, 10) == WHOLE[640:650]
    # What was asked for first goes, then the new place is asked for; what came after the
    # place left goes back to the film's own priority.
    assert handle.told[0] == ("clear",)
    assert [t[1] for t in handle.told if t[0] == "deadline"] == [5, 6]
    assert ordered[-1] == [(4, torrents.FILM_PRIORITY), (5, torrents.FILM_PRIORITY)]
    # And the question left behind stops waiting, asking for nothing more.
    waiting.join(2)
    assert not waiting.is_alive() and got == [None]
    assert 2 not in [t[1] for t in handle.told if t[0] == "deadline"]

    # A newer question just on from there isn't a jump: nothing is let go.
    handle.told.clear()
    on = joined.film(1)
    assert on is not None and on.read(468, 10) == WHOLE[768:778]
    assert ("clear",) not in handle.told


def test_a_film_being_checked_says_so() -> None:
    import libtorrent as lt

    def told(state: object) -> SimpleNamespace:
        return SimpleNamespace(state=state, progress_ppm=50_000, is_seeding=False)

    assert torrents.checking(told(lt.torrent_status.states.checking_files))
    assert torrents.checking(told(lt.torrent_status.states.checking_resume_data))
    assert not torrents.checking(told(lt.torrent_status.states.downloading))
    assert not torrents.checking(SimpleNamespace())  # a stand-in that says nothing of it


def test_a_films_status_while_its_checked_isnt_how_much_is_here(tmp_path: Path) -> None:
    joined, handle = joined_for(tmp_path, 0)
    looks = {"state": "checking_files"}

    def status() -> SimpleNamespace:
        return SimpleNamespace(
            state=looks["state"], progress_ppm=50_000, is_seeding=False, num_peers=0,
            num_seeds=0, download_rate=0,
        )  # fmt: skip

    handle.status = status  # type: ignore[method-assign]
    assert joined.status()["state"] == "checking"  # the owner's "here: 5%" while it looked
    looks["state"] = "downloading"
    assert joined.status()["state"] == "fetching"


class StandInSession:
    def __init__(self) -> None:
        self.handle = StandInHandle()
        self.added: list[object] = []
        self.removed: list[object] = []

    def add_torrent(self, params: object) -> StandInHandle:
        self.added.append(params)
        return self.handle

    def remove_torrent(self, handle: object, *how: object) -> None:
        self.removed.append(handle)


def test_each_file_of_a_torrent_has_its_own_address(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    session = StandInSession()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    player = torrents.Player(tmp_path)
    try:
        first = player.play(HASH, 0, [])["url"]
        session.handle.joined = player._joined[HASH]
        assert first.endswith(f"/{HASH}/0")

        def fetch(url: str) -> bytes:
            host = url.split("/")[2]
            connection = http.client.HTTPConnection(host, timeout=10)
            connection.request("GET", "/" + url.split("/", 3)[3])
            answer = connection.getresponse()
            assert answer.status == 200
            return answer.read()

        assert fetch(first) == WHOLE[0:300]
        # Play Next: the same torrent, the next file. Its own address, its own bytes.
        second = player.play(HASH, 1, [])["url"]
        assert second.endswith(f"/{HASH}/1") and second != first
        assert fetch(second) == WHOLE[300:800]
        assert player._joined[HASH].name == "E2.mkv"
        # An address with no file in it is the film the torrent is for.
        assert fetch(second.rsplit("/", 1)[0]) == WHOLE[300:800]
        # No such file, or an address that isn't one: not found.
        for wrong in (
            f"{second.rsplit('/', 1)[0]}/9",
            f"{second}/1",
            f"{second.rsplit('/', 1)[0]}/x",
        ):
            connection = http.client.HTTPConnection(wrong.split("/")[2], timeout=10)
            connection.request("GET", "/" + wrong.split("/", 3)[3])
            assert connection.getresponse().status == 404
    finally:
        player.stop()


class TurningAway(StandInSession):
    def __init__(self) -> None:
        super().__init__()
        self.filters: list[object] = []

    def set_ip_filter(self, rules: object) -> None:
        self.filters.append(rules)


def test_sharers_let_go_are_turned_away_for_a_while_then_let_back(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    session = TurningAway()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    monkeypatch.setattr(torrents.Player, "_close_idle", lambda self: None)
    player = torrents.Player(tmp_path)
    try:
        player.play(HASH, 0, [])
        let_go = player._joined[HASH].let_go
        assert let_go.func == player._let_go_of  # type: ignore[union-attr]
        assert let_go.keywords == {"by": player._joined[HASH]}  # type: ignore[union-attr]
        player._let_go_of([far(1)])
        rules = session.filters[-1]
        assert rules.access(far(1)) == 1 and rules.access(far(2)) == 0  # type: ignore[attr-defined]
        player._let_go_of([far(1)])  # already turned away: libtorrent isn't told again
        player._let_go_of([])  # nobody's time is up: nor now
        assert len(session.filters) == 1
        player._turned_away[far(1)] = time.monotonic() - 1  # its time is up
        player._let_go_of([])
        assert session.filters[-1].access(far(1)) == 0  # type: ignore[attr-defined]
        assert player._turned_away == {}

        # libtorrent turning the filter down: nobody's taken as turned away.
        def refuses(rules: object) -> None:
            raise RuntimeError("no")

        session.set_ip_filter = refuses  # type: ignore[method-assign]
        player._let_go_of([far(2)])
        assert player._turned_away == {}
    finally:
        player.stop()


def test_a_sharer_another_torrent_is_connected_to_is_left_be(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-23: libtorrent's filter turns a sharer away from every torrent joined, so one
    holding up a film's next piece is left be while a download under way beside it is
    connected to it."""

    class EachItsOwn(TurningAway):
        def add_torrent(self, params: object) -> StandInHandle:
            self.added.append(params)
            return StandInHandle()

    session = EachItsOwn()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    monkeypatch.setattr(torrents.Player, "_close_idle", lambda self: None)
    player = torrents.Player(tmp_path)
    beside = "cd" * 20
    try:
        player.play(HASH, 0, [])
        player.play(beside, 0, [])
        film, download = player._joined[HASH], player._joined[beside]
        download.handle.get_peer_info = lambda: [sharer(1, 300_000)]  # type: ignore[attr-defined]
        film.handle.get_peer_info = lambda: [sharer(1, 0), sharer(2, 0)]  # type: ignore[attr-defined]
        assert film.let_go is not None
        film.let_go([far(1), far(2)])
        assert set(player._turned_away) == {far(2)}
        rules = session.filters[-1]
        assert rules.access(far(1)) == 0 and rules.access(far(2)) == 1  # type: ignore[attr-defined]
        # One being left counts for nothing; nor does a torrent that can't say.
        download.removing = True
        film.let_go([far(1)])
        assert set(player._turned_away) == {far(1), far(2)}
        download.removing = False

        def gone() -> list[object]:
            raise RuntimeError("invalid torrent handle")

        download.handle.get_peer_info = gone  # type: ignore[attr-defined]
        player._turned_away.clear()
        film.let_go([far(1)])
        assert set(player._turned_away) == {far(1)}
    finally:
        player.stop()


# ---- a torrent whose film isn't one is refused (2026-11-18) ------------------------------

PROGRAM = [("A Film 2026 1080p/A Film 2026 1080p.exe", 3 * PIECE + 17)]


class ProgramFiles(StandInFiles):
    def num_files(self) -> int:
        return len(PROGRAM)

    def file_path(self, index: int) -> str:
        return PROGRAM[index][0]

    def file_size(self, index: int) -> int:
        return PROGRAM[index][1]

    def file_offset(self, index: int) -> int:
        return 0


class ProgramInfo(StandInInfo):
    def files(self) -> ProgramFiles:
        return ProgramFiles()


class ProgramHandle(StandInHandle):
    """A torrent with a film's name whose one file is a program. Its details come once
    `details` is set, as a magnet link's do a moment after it's joined."""

    def __init__(self) -> None:
        super().__init__()
        self.details = threading.Event()
        self.read_from: list[int] = []

    def torrent_file(self) -> ProgramInfo | None:  # type: ignore[override]
        return ProgramInfo() if self.details.is_set() else None

    def have_piece(self, piece: int) -> bool:
        self.read_from.append(piece)
        return True

    def status(self) -> SimpleNamespace:
        return SimpleNamespace(
            state="downloading_metadata", progress_ppm=0, is_seeding=False, num_peers=0,
            num_seeds=0, download_rate=0,
        )  # fmt: skip

    def get_peer_info(self) -> list[object]:
        return []


class QueuedHandle(ProgramHandle):
    """Its details never come unless they're let; it says when it's put first in the queue."""

    def __init__(self) -> None:
        super().__init__()
        self.tops = 0

    def queue_position_top(self) -> None:
        self.tops += 1


def test_a_programs_torrent_fetches_nothing_and_isnt_played(tmp_path: Path) -> None:
    handle = ProgramHandle()
    joined = torrents._Joined(handle, HASH, None, tmp_path)
    assert not joined.ready(0)  # no details yet: still being found
    assert joined.refused is None
    handle.details.set()
    assert not joined.ready(1)
    assert joined.refused == "That isn't a film: it's a program (.exe), so it wasn't downloaded."
    # Nothing of it is fetched from the moment its details are here (libtorrent fetches every
    # file of a torrent until it's told otherwise), nothing is asked for first, and nothing
    # is read or handed to a player.
    assert handle.told == [("files", [0])]
    assert joined.path is None and joined.read(0, 100) is None and handle.read_from == []
    assert not joined.ready(5)  # asked again: refused at once, not waited on


class ProgramSession(StandInSession):
    def __init__(self) -> None:
        self.handle = ProgramHandle()
        self.added: list[object] = []
        self.removed: list[tuple[object, ...]] = []

    def add_torrent(self, params: object) -> ProgramHandle:  # type: ignore[override]
        self.added.append(params)
        return self.handle

    def remove_torrent(self, handle: object, *how: object) -> None:
        self.removed.append((handle, *how))


def removed_soon(session: ProgramSession, wait_s: float = 5) -> list[tuple[object, ...]]:
    """What the torrent was left with, once it has been. A refused torrent is said to be
    refused the moment it's taken out of the films being played, and libtorrent is told to
    leave it a moment later, by whichever thread found it out (`Player._refuse`): asked in
    between, nothing has been removed yet (the test that asked failed one run in four)."""
    until = time.monotonic() + wait_s
    while not session.removed and time.monotonic() < until:
        time.sleep(0.02)
    return session.removed


def ask_address(url: str) -> tuple[int, float]:
    began = time.monotonic()
    connection = http.client.HTTPConnection(url.split("/")[2], timeout=20)
    connection.request("GET", "/" + url.split("/", 3)[3])
    status = connection.getresponse().status
    return status, time.monotonic() - began


def test_a_programs_torrent_is_left_and_the_app_is_told_why(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import libtorrent as lt

    session = ProgramSession()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    cache = tmp_path / "cache"
    (cache / "torrents").mkdir(parents=True)
    # What libtorrent knew of it from a play the day before goes; the rest of the cache, and
    # anything outside it, stays.
    resume = cache / "torrents" / f".{HASH}.resume"
    resume.write_bytes(b"d4:infoe")
    other = cache / "torrents" / "Another Film" / "film.mkv"
    other.parent.mkdir()
    other.write_bytes(b"film")
    player = torrents.Player(cache, movies=tmp_path / "Movies")
    why = "That isn't a film: it's a program (.exe), so it wasn't downloaded."
    try:
        url = player.play(HASH, None, [])["url"]
        assert player.status(HASH)["state"] == "finding"
        # The film player asks its address, and waits for the torrent's details...
        threading.Timer(0.3, session.handle.details.set).start()
        status, took = ask_address(url)
        # ...which show it's a program: the player is told no at once.
        assert status == 415 and took < 3
        assert session.handle.read_from == []
        # The torrent is left, and libtorrent deletes what it fetched of it in the cache.
        assert removed_soon(session) == [(session.handle, lt.session.delete_files)]
        assert not resume.exists() and other.exists()
        # The app is told why, in the owner's words, for as long as it asks.
        said = player.status(HASH)
        assert (said["state"], said["refused"], said["keep_error"]) == ("refused", why, None)
        assert said["progress"] == 0 and said["bytes_per_second"] == 0
        # Asked to play it again, it's refused at once: it isn't joined again.
        with pytest.raises(torrents.TorrentError) as caught:
            player.play(HASH, None, [])
        assert caught.value.message == why and len(session.added) == 1
        # Asked to download it, it says why it couldn't be.
        kept = player.keep(HASH, None, [], "A Film (2026)")
        assert (kept["state"], kept["keep_error"], kept["keeping"]) == ("refused", why, False)
        assert len(session.added) == 1
        # Closing it (the app leaving the player) is nothing more to do.
        player.close(HASH)
        assert len(session.removed) == 1
    finally:
        player.stop()


def test_every_torrent_joined_runs_at_once(monkeypatch: pytest.MonkeyPatch) -> None:
    """libtorrent's own limit of three kept a film played while a season downloaded waiting at
    the back of its queue, with nobody connected ("Nobody is sharing this one", 2026-12-01)."""
    import libtorrent as lt

    told: dict[str, object] = {}
    monkeypatch.delenv(torrents.REPLAY_ENV, raising=False)
    monkeypatch.setattr(lt, "session", lambda settings: told.update(settings))
    torrents._new_session()
    assert told["active_downloads"] == told["active_seeds"] == 20
    assert told["active_limit"] == 40 and told["dont_count_slow_torrents"] is False


def test_every_tracker_a_way_names_is_asked_at_once(monkeypatch: pytest.MonkeyPatch) -> None:
    """A magnet's trackers are each a tier of their own: libtorrent's own way asked only the
    first until it failed, seconds for one that never answers (2026-12-20)."""
    import libtorrent as lt

    told: dict[str, object] = {}
    monkeypatch.delenv(torrents.REPLAY_ENV, raising=False)
    monkeypatch.setattr(lt, "session", lambda settings: told.update(settings))
    torrents._new_session()
    assert told["announce_to_all_trackers"] is True and told["announce_to_all_tiers"] is True


def test_a_film_played_goes_first_in_the_queue(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """One that's only being downloaded doesn't."""
    session = ProgramSession()
    session.handle = QueuedHandle()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    monkeypatch.setattr(torrents.Player, "_close_idle", lambda self: None)
    player = torrents.Player(tmp_path / "cache", movies=tmp_path / "Movies")
    try:
        player.keep(HASH, 0, [], "A Film (2026)")
        assert session.handle.tops == 0  # only being downloaded: where libtorrent put it
        player.play(HASH, 0, [])
        assert session.handle.tops == 1  # played: first
    finally:
        session.handle.details.set()  # (what's waiting for its details stops waiting)
        player.stop()


def test_a_programs_torrent_being_downloaded_is_left_with_why(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A download with no player asking: its details are looked for every two seconds
    (`_close_idle`), and the refusal is why it couldn't be downloaded."""
    import libtorrent as lt

    session = ProgramSession()
    session.handle.details.set()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    player = torrents.Player(tmp_path / "cache", movies=tmp_path / "Movies")
    try:
        assert player.keep(HASH, None, [], "A Film (2026)")["keeping"]
        until = time.monotonic() + 10
        while player.status(HASH)["state"] != "refused" and time.monotonic() < until:
            time.sleep(0.1)
        said = player.status(HASH)
        assert said["state"] == "refused" and not said["keeping"]
        assert said["keep_error"] == said["refused"] == torrents.not_a_film("x.exe")
        assert removed_soon(session) == [(session.handle, lt.session.delete_files)]
        assert not (tmp_path / "Movies").exists()
    finally:
        player.stop()


def test_a_programs_torrent_being_downloaded_is_left_the_moment_its_details_come(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Not at the next look two seconds on: until its film is chosen, libtorrent fetches
    every file of it. (The two-second look is kept from running here, so only the quick
    one can leave it.)"""
    import libtorrent as lt

    session = ProgramSession()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    monkeypatch.setattr(torrents.Player, "_close_idle", lambda self: None)
    player = torrents.Player(tmp_path / "cache", movies=tmp_path / "Movies")
    try:
        assert player.keep(HASH, None, [], "A Film (2026)")["keeping"]
        time.sleep(0.3)
        assert session.removed == []  # its details haven't come: nothing to choose yet
        session.handle.details.set()
        until = time.monotonic() + 5
        while not session.removed and time.monotonic() < until:
            time.sleep(0.05)
        assert session.removed == [(session.handle, lt.session.delete_files)]
        said = player.status(HASH)
        assert said["state"] == "refused"
        assert said["keep_error"] == torrents.not_a_film("x.exe")
    finally:
        player.stop()


def test_the_player_letting_go_as_the_next_is_kept_doesnt_leave_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """The episode before is closed (its player shut) on one line as this one's Download is
    asked for on another: joined, it was left before it was known to be kept (2026-12-25)."""
    session = ProgramSession()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    monkeypatch.setattr(torrents.Player, "_close_idle", lambda self: None)
    player = torrents.Player(tmp_path / "cache", movies=tmp_path / "Movies")
    real = player.play

    def then_closed(*args: object, **more: object) -> dict[str, object]:
        answer = real(*args, **more)  # type: ignore[arg-type]
        player.close(HASH)
        return answer

    monkeypatch.setattr(player, "play", then_closed)
    try:
        assert player.keep(HASH, None, [], "A Film (2026)")["keeping"]
        assert session.removed == [] and player.status(HASH)["keeping"]
    finally:
        player.stop()


def test_another_file_of_a_kept_torrent_that_isnt_a_video_isnt_fetched(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(sys.modules[__name__], "FILES", [*FILES[:2], ("Show/notes.txt", 40)])
    joined, handle = joined_for(tmp_path, 0)
    joined.keep_name = "Show S01E01"
    assert joined.film(2) is None
    assert handle.raised == [] and joined.beside is None
    assert joined.film(1) is not None  # E2.mkv, beside it


# ---- a film libtorrent stops over its files, and what the log says (2026-12-21) ------------


class StoppedHandle(StandInHandle):
    """A torrent libtorrent has stopped over its files: with its error, or only sending on
    what it has. Started again, it stops again unless `heals`."""

    def __init__(self, *, upload_mode: bool = False, heals: bool = False) -> None:
        super().__init__()
        self.upload_mode, self.heals, self.stopped = upload_mode, heals, True
        self.here, self.again, self.resumed, self.queued = 0, 0, 0, False

    def status(self) -> SimpleNamespace:
        import libtorrent as lt

        error = SimpleNamespace(value=lambda: 24 if self.stopped and not self.upload_mode else 0)
        only_sending = self.stopped and self.upload_mode
        return SimpleNamespace(
            state="downloading", progress_ppm=50_000, is_seeding=False, num_peers=0, num_seeds=0,
            download_rate=0, errc=error, total_wanted_done=self.here,
            flags=lt.torrent_flags.upload_mode if only_sending else lt.torrent_flags.auto_managed,
        )  # fmt: skip

    def trackers(self) -> list[dict[str, object]]:
        return [{"url": "udp://t.example:80/a", "verified": True}, {"url": "udp://u.example:80"}]

    def unset_flags(self, flags: object) -> None:
        self.again += 1

    def clear_error(self) -> None:
        self.stopped = not self.heals

    def set_flags(self, flags: object) -> None:
        self.queued = True

    def resume(self) -> None:
        self.resumed += 1


def _stopped(
    tmp_path: Path, **how: bool
) -> tuple[torrents.Player, torrents._Joined, StoppedHandle]:
    handle = StoppedHandle(**how)
    player = torrents.Player(tmp_path)
    joined = torrents._Joined(handle, HASH, 0, tmp_path / "torrents")
    return player, joined, handle


@pytest.mark.parametrize("upload_mode", [False, True])
def test_a_film_stopped_over_its_files_is_started_again(tmp_path: Path, upload_mode: bool) -> None:
    """libtorrent stops a torrent for good at one file it couldn't open, however soon that had
    passed: the film stood still, and "nobody is sharing" it was said."""
    player, joined, handle = _stopped(tmp_path, upload_mode=upload_mode, heals=True)
    player._mend(joined, 100.0)
    assert handle.again == 1 and not handle.stopped
    # Stopped while what's here was looked through, it's paused and out of the queue too.
    assert handle.resumed == 1 and handle.queued
    player._mend(joined, 102.0)  # going again: nothing more is done
    assert handle.again == 1 and joined.status()["state"] != "failed"


def test_one_that_stops_each_time_is_said_to_have_failed_and_tried_more_slowly(
    tmp_path: Path,
) -> None:
    player, joined, handle = _stopped(tmp_path)
    states = []
    for now in range(100, 141, 2):  # looked at every two seconds
        player._mend(joined, float(now))
        states.append(joined.status()["state"])
    # Tried at once, and every ten seconds; after three with nothing more of it, it's said.
    assert states[:10] == ["finding"] * 10 and states[-1] == "failed"
    assert handle.again == 4  # at 100, 110, 120 and 130: the next is a minute on
    player._mend(joined, 189.0)
    assert handle.again == 4
    player._mend(joined, 190.0)
    assert handle.again == 5
    # More of it came: it isn't failing any more, and is tried as at first.
    handle.here = 5_000
    player._mend(joined, 251.0)
    assert handle.again == 6 and joined.status()["state"] != "failed"


class LonelyHandle(HandleOfBoth):
    """A torrent whose sharers come and go, and what it was asked to do about that."""

    def __init__(self) -> None:
        super().__init__()
        self.came, self.sent, self.progress = 0, 0, 50_000
        self.asked: list[float] = []
        self.dht: list[float] = []
        self.now = 0.0

    def is_valid(self) -> bool:
        return True

    def status(self) -> SimpleNamespace:
        return SimpleNamespace(
            state="downloading", progress_ppm=self.progress, is_seeding=False,
            num_peers=1, num_seeds=0, download_rate=0, total_payload_download=self.came,
        )  # fmt: skip

    def force_reannounce(self) -> None:
        self.asked.append(self.now)

    def force_dht_announce(self) -> None:
        self.dht.append(self.now)


def test_a_film_nobody_sends_any_more_has_its_sharers_asked_for_again(tmp_path: Path) -> None:
    """2026-12-30: with the internet away some minutes, libtorrent gave up on every sharer it had,
    and the film stood still until its trackers' next turn, often half an hour later."""
    handle = LonelyHandle()
    player = torrents.Player(tmp_path)
    joined = torrents._Joined(handle, HASH, 0, tmp_path / "torrents")

    def looks(until: float) -> None:
        while handle.now < until:
            handle.now += 2.0
            handle.came += handle.sent
            player._ask_again(joined, handle.now)

    handle.sent = 5_000
    looks(100)
    assert handle.asked == []  # it's coming
    handle.sent = 0  # (the one still connected has no more of it than is here)
    looks(158)
    assert handle.asked == []  # a minute with nothing of it, and it's asked
    looks(420)
    assert handle.asked == [160.0, 280.0, 400.0] and handle.dht == [160.0]
    # After half an hour of nobody, less often.
    looks(5000)
    late = [when for when in handle.asked if when > 100.0 + torrents.ASK_SOON_FOR_S]
    assert late and all(b - a >= torrents.ASK_LATER_S for a, b in zip(late, late[1:], strict=False))
    # Some of it came, and no more: a minute first, and then as at the start.
    before, handle.sent = len(handle.asked), 5_000
    looks(5010)
    handle.sent = 0
    looks(5070)
    assert len(handle.asked) == before + 1 and handle.asked[-1] == 5070.0
    # All of it here, or being left: nobody is needed.
    handle.progress = 1_000_000
    looks(6000)
    handle.progress, joined.closed = 50_000, True
    looks(7000)
    assert len(handle.asked) == before + 1


def test_a_full_disk_is_said_and_the_film_carries_on_once_theres_room(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    room = {"free": torrents.ROOM_BYTES - 1}
    monkeypatch.setattr(torrents, "_free_space", lambda folder: room["free"])
    player, joined, handle = _stopped(tmp_path, upload_mode=True, heals=True)
    with caplog.at_level("INFO", logger="musicorg.torrents"):
        for now in range(100, 200, 2):
            player._mend(joined, float(now))
    assert joined.status()["state"] == "full" and handle.again == 0
    assert caplog.text.count("the disk is full") == 1  # said once, not every two seconds
    room["free"] = torrents.ROOM_BYTES
    player._mend(joined, 200.0)
    assert handle.again == 1
    player._mend(joined, 202.0)
    assert joined.status()["state"] == "finding"


def test_a_disk_that_cant_be_asked_isnt_called_full(tmp_path: Path) -> None:
    assert torrents._free_space(tmp_path / "torrents") > 0  # not made yet: its parent's disk
    assert torrents._free_space(tmp_path / "no" / "such") == torrents.ROOM_BYTES


def test_a_films_start_is_logged_and_so_is_one_that_never_came(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, caplog: pytest.LogCaptureFixture
) -> None:
    """A film that didn't start left nothing in the log. Never its name, id or anyone's
    address."""
    session = StandInSession()
    session.handle = StoppedHandle()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    player = torrents.Player(tmp_path)
    try:
        with caplog.at_level("INFO", logger="musicorg.torrents"):
            player.play(HASH, 0, ["udp://t.example:80/a"])
            session.handle.joined = player._joined[HASH]
            player.close(HASH)
            left = [r.getMessage() for r in caplog.records if "without starting" in r.getMessage()]
            caplog.clear()
            session.handle = StandInHandle()
            url = player.play(HASH, 0, [])["url"]
            session.handle.joined = player._joined[HASH]
            connection = http.client.HTTPConnection(url.split("/")[2], timeout=10)
            connection.request("GET", "/" + url.split("/", 3)[3])
            assert connection.getresponse().read() == WHOLE[0:300]
            player.close(HASH)
    finally:
        player.stop()
    assert len(left) == 1 and "finding" in left[0] and "1 of 2 trackers answered" in left[0]
    said = [r.getMessage() for r in caplog.records]
    assert sum("a film started: its details in" in one for one in said) == 1
    assert not any("without starting" in one for one in said)
    for private in (HASH, "E1", "example", "127.0.0.1"):
        assert not any(private in one for one in [*left, *said])


def test_whether_any_tracker_answered_is_told(tmp_path: Path) -> None:
    _, joined, _ = _stopped(tmp_path)
    assert joined.status()["trackers_answered"] == 1
    assert torrents.refused_status(HASH, "Not a film.", kept=False)["trackers_answered"] == 0


def test_a_film_being_left_isnt_started_again(tmp_path: Path) -> None:
    """It's paused while it's written out, and what's here mustn't change meanwhile."""
    player, joined, handle = _stopped(tmp_path, heals=True)
    joined.closed = True
    player._mend(joined, 100.0)
    assert handle.again == handle.resumed == 0


def test_one_stopped_while_whats_here_is_looked_through_says_so(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Said to be checking, it would be waited for for ever."""
    player, joined, _ = _stopped(tmp_path)
    monkeypatch.setattr(torrents, "checking", lambda told: True)
    assert joined.status()["state"] == "checking"
    monkeypatch.setattr(torrents, "_free_space", lambda folder: 0)
    player._mend(joined, 100.0)
    assert joined.status()["state"] == "full"


def test_a_trackers_unreadable_words_never_fail_a_film(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Why a tracker refused comes in its own words, and libtorrent can't give ones that
    aren't UTF-8: how the film is doing is still told, and it can still be left."""
    session = StandInSession()
    session.handle = StoppedHandle(heals=True)

    def unreadable() -> list[dict[str, object]]:
        return [{"message": "Торрент не найден".encode("cp1251").decode("utf-8")}]

    session.handle.trackers = unreadable  # type: ignore[attr-defined]
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    player = torrents.Player(tmp_path)
    try:
        player.play(HASH, 0, [])
        assert player.status(HASH)["trackers_answered"] is None  # not "none answered"
        player.close(HASH)
        assert HASH not in player._joined
    finally:
        player.stop()


def test_nothing_is_joined_once_the_player_has_stopped_for_good(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    session = StandInSession()
    monkeypatch.setattr(torrents, "_new_session", lambda: session)
    player = torrents.Player(tmp_path)
    player.play(HASH, 0, [])
    player.stop()
    with pytest.raises(torrents.TorrentError, match="closing"):
        player.play(HASH, 0, [])
    assert len(session.added) == 1


def test_a_film_being_kept_that_gets_nowhere_doesnt_keep_the_computer_awake(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    now = 1000.0
    monkeypatch.setattr(torrents.time, "monotonic", lambda: now)
    player = torrents.Player(tmp_path, movies=tmp_path / "Movies")
    joined, handle = joined_for(tmp_path, 0)
    told = SimpleNamespace(total_payload_download=0, progress_ppm=0)
    monkeypatch.setattr(handle, "status", lambda: told, raising=False)
    player._joined[HASH] = joined
    assert player.keeping_busy() is None  # it's only being played
    joined.keep_name = "A Film (1922)"
    assert player.keeping_busy() is True  # just asked for: it's given its time
    now += torrents.STALLED_S - 1
    assert player.keeping_busy() is True
    now += 2
    assert player.keeping_busy() is False  # nobody has sent any of it for ten minutes
    told.total_payload_download = 16384
    assert player.keeping_busy() is True  # somebody does
    now += torrents.STALLED_S + 1
    told.progress_ppm = 10  # looked through from its start: nothing comes, but it gets on
    assert player.keeping_busy() is True
    now += torrents.STALLED_S + 1
    assert player.keeping_busy() is False
    joined.saving = True  # all here, and being converted or copied: however long that takes
    assert player.keeping_busy() is True
    joined.saving, joined.kept_path = False, str(tmp_path / "A Film (1922).mkv")
    assert player.keeping_busy() is None  # kept


class GoneHandle(StandInHandle):
    def is_valid(self) -> bool:
        return False  # nothing of it is asked: these tests are about the session

    def status(self) -> object:
        raise RuntimeError("invalid torrent handle used")


class RestingSession(StandInSession):
    """One that says things back too, so the thread that hears it holds on to it."""

    def __init__(self) -> None:
        super().__init__()
        self.handle = GoneHandle()

    def wait_for_alert(self, ms: int) -> None:
        time.sleep(0.005)

    def pop_alerts(self) -> list[object]:
        return []


def rested(player: torrents.Player, wait_s: float = 5) -> bool:
    until = time.monotonic() + wait_s
    while player.running() and time.monotonic() < until:
        time.sleep(0.005)
    return not player.running() and player._rested.wait(wait_s)


@pytest.fixture
def sessions(monkeypatch: pytest.MonkeyPatch) -> list[weakref.ref[RestingSession]]:
    """Every session of libtorrent's that was started, held on to by nobody here."""
    started: list[weakref.ref[RestingSession]] = []

    def new() -> RestingSession:
        session = RestingSession()
        started.append(weakref.ref(session))
        return session

    monkeypatch.setattr(torrents, "_new_session", new)
    monkeypatch.setattr(torrents, "LOOK_S", 0.01)
    monkeypatch.setattr(torrents, "REST_AFTER_S", 0.1)
    return started


def test_libtorrent_rests_once_nothing_has_been_open_for_a_while(
    tmp_path: Path, sessions: list[weakref.ref[RestingSession]]
) -> None:
    """It ran on for good after the first film, for weeks with the app in the menu bar
    (2026-12-23)."""
    player = torrents.Player(tmp_path)
    try:
        address = player.play(HASH, 0, [])["url"]
        time.sleep(0.3)
        assert player.running() and sessions[0]() is not None  # a film is open: it stays
        # One still being left counts too: what's here of it may not be noted yet.
        player._parting["cd" * 20] = player._joined[HASH]
        player.close(HASH)
        time.sleep(0.3)
        assert player.running()
        player._parting.clear()
        assert rested(player)
        assert sessions[0]() is None  # really ended: nothing holds on to it
        with pytest.raises(OSError):
            ask_address(address)
        # The next film starts it all again, at an address of its own.
        again = player.play(HASH, 0, [])["url"]
        assert player.running() and len(sessions) == 2
        assert ask_address(again.replace(HASH, "ef" * 20))[0] == 404  # it answers
        player.close(HASH)
        assert rested(player)  # and it rests again after that one
    finally:
        player.stop()  # while it rests: nothing to do
    assert len(sessions) == 2


def test_a_film_played_as_libtorrent_is_being_ended_waits_for_that(
    tmp_path: Path, sessions: list[weakref.ref[RestingSession]]
) -> None:
    player = torrents.Player(tmp_path)
    player._rested.clear()  # it's being ended this moment
    began = time.monotonic()
    threading.Timer(0.3, player._rested.set).start()
    try:
        player.play(HASH, 0, [])
        assert time.monotonic() - began >= 0.25 and len(sessions) == 1
    finally:
        player.stop()


def test_a_film_played_just_before_the_rest_calls_it_off(
    tmp_path: Path,
    sessions: list[weakref.ref[RestingSession]],
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setattr(torrents, "REST_AFTER_S", 1000.0)
    player = torrents.Player(tmp_path)
    try:
        player.play(HASH, 0, [])
        player._quiet_since = 1.0  # as if the look had begun just before it was played
        assert player._rest() is False
        assert player.running() and player._quiet_since is None
    finally:
        player.stop()
    assert player._rest() is False  # nor once the engine has stopped
