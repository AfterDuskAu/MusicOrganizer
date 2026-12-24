"""Subtitles from add-ons (2026-12-24): what's asked and told, which are taken, and what's made
of a stranger's file. Every add-on and every file here is made up."""

from __future__ import annotations

import io
import ipaddress
import threading
import time
from collections.abc import Iterator
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

import pytest

from musicorg import addons, rpc, subtitles
from musicorg.errors import ReplayMissError, UserError

ENGLISH = ["en", "eng", "English"]
SRT = "1\n00:00:01,000 --> 00:00:02,500\nIt's a café.\n\n2\n00:00:03,000 --> 00:00:04,000\nYes.\n"


def addon(name: str, *resources: Any, prefixes: tuple[str, ...] = ("tt",)) -> dict[str, Any]:
    raw = {"id": name, "name": name, "version": "1", "types": ["movie", "series"],
           "idPrefixes": list(prefixes), "resources": list(resources)}  # fmt: skip
    return addons.read_manifest(f"https://{name}.example/set-up/manifest.json", raw)


def said(*langs: Any, at: str = "https://files.example") -> dict[str, Any]:
    given = [{"id": str(n), "url": f"{at}/{n}.srt", "lang": lang} for n, lang in enumerate(langs)]
    return {"subtitles": given}


@pytest.fixture
def answers(monkeypatch: pytest.MonkeyPatch) -> dict[str, Any]:
    """What each made-up add-on answers, by its name; `asked` is every address asked."""
    kept: dict[str, Any] = {"asked": []}

    def answer(url: str) -> Any:
        kept["asked"].append(url)
        found = kept[url.split("//")[1].split(".")[0]]
        if isinstance(found, Exception):
            raise found
        return found

    monkeypatch.setattr(addons, "_http", answer)
    return kept


def test_only_those_that_offer_subtitles_are_asked_and_told_only_which_film(
    answers: dict[str, Any],
) -> None:
    mine = [
        addon("films", "stream", "meta"),
        addon("subs", "subtitles"),
        addon("anime", "subtitles", prefixes=("kitsu:",)),
        addon("movies", {"name": "subtitles", "types": ["movie"], "idPrefixes": ["tt"]}),
    ]
    answers["subs"] = said("eng")
    found = addons.subtitles_for(mine, "series", "tt123:1:2", ENGLISH)
    # The kind and the id, as for ways to play: no name, size or hash of the film's file.
    assert answers["asked"] == ["https://subs.example/set-up/subtitles/series/tt123:1:2.json"]
    assert found == {
        "subtitles": [{"addon_id": mine[1]["id"], "addon": "subs",
                       "url": "https://files.example/0.srt"}],
        "problems": [],
    }  # fmt: skip


def test_only_the_language_asked_for_is_taken(answers: dict[str, Any]) -> None:
    mine = [addon("subs", "subtitles")]
    for lang, taken in [("eng", 1), ("EN", 1), ("en-US", 1), ("English (SDH)", 1), ("fre", 0),
                        ("", 0), (None, 0), (["eng"], 0), ("engraved", 0)]:  # fmt: skip
        answers["subs"] = said(lang)
        found = addons.subtitles_for(mine, "movie", "tt1", ENGLISH)["subtitles"]
        assert len(found) == taken, lang


def test_three_at_most_one_of_each_add_on_first_in_the_owners_order(
    answers: dict[str, Any],
) -> None:
    mine = [addon(name, "subtitles") for name in ("one", "two", "slow", "three")]
    answers |= {
        "one": said("eng", "eng", "eng", at="https://a.example"),
        "two": said("fre", "eng", "eng", at="https://b.example"),
        "slow": addons.AddonError("slow.example took too long to answer."),
        "three": {"subtitles": "none"},
    }
    found = addons.subtitles_for(mine, "movie", "tt1", ENGLISH)
    assert [one["url"] for one in found["subtitles"]] == [
        "https://a.example/0.srt", "https://b.example/1.srt", "https://a.example/1.srt",
    ]  # fmt: skip
    assert [one["addon"] for one in found["problems"]] == ["slow"]


def test_an_answer_of_another_shape_is_nothing(answers: dict[str, Any]) -> None:
    mine = [addon("subs", "subtitles")]
    for odd in (None, [], "text", {}, {"subtitles": {"url": "x"}},
                {"subtitles": [None, 3, {"lang": "eng"}, {"lang": "eng", "url": 5}]}):  # fmt: skip
        answers["subs"] = odd
        assert addons.subtitles_for(mine, "movie", "tt1", ENGLISH)["subtitles"] == []


def test_a_file_on_this_computer_or_the_home_network_is_never_asked_for() -> None:
    """An add-on on the internet naming one would have the engine ask the router for it."""
    far, here = addon("far", "subtitles"), addon("here", "subtitles")
    # This computer's own addresses, worked out here rather than written.
    near, near_6 = str(ipaddress.IPv4Address(0x7F000001)), str(ipaddress.IPv6Address(1))
    here["base"] = f"http://{near}:7000"
    for url in (f"http://{near}/x", "http://localhost:1/x", "http://LOCALHOST./x", f"http://[{near_6}]/x",
                f"http://{0x7F000001}/x", "http://0x7f.1/x", "http://printer.local/x",
                "http://router/x", "file:///etc/hosts", "ftp://files.example/x", "//files.example",
                "http://files.example:port/x", "memory://x", "http://"):  # fmt: skip
        assert not addons._may_ask(url, far), url
    assert addons._may_ask("https://files.example/a.srt", far)
    assert addons._may_ask(f"http://{near}:7001/a.srt", here)  # an add-on the owner runs here


class Answer:
    def __init__(self, status: int = 200, body: bytes = b"", to: str | None = None) -> None:
        self.status_code, self.body, self.is_redirect = status, body, to is not None
        self.headers = {"location": to} if to else {}

    def __enter__(self) -> Answer:
        return self

    def __exit__(self, *_: object) -> None: ...

    @property
    def raw(self) -> Any:
        self.stream = getattr(self, "stream", None) or io.BytesIO(self.body)
        return self

    def read1(self, size: int, decode_content: bool) -> bytes:
        return self.stream.read(size)


def fetching(monkeypatch: pytest.MonkeyPatch, web: dict[str, Answer]) -> list[str]:
    asked: list[str] = []

    class Session:
        def get(self, url: str, **how: Any) -> Answer:
            assert how["stream"] and how["timeout"] and how["allow_redirects"] is False
            asked.append(url)
            return web[url]

    monkeypatch.delenv("MUSICORG_REPLAY_DIR")
    monkeypatch.setattr(addons, "_session", Session)
    far = str(ipaddress.IPv4Address(0x08080808))
    monkeypatch.setattr(addons.socket, "getaddrinfo", lambda *_: [(2, 1, 6, "", (far, 0))])
    return asked


def test_a_file_is_followed_bounded_and_read(monkeypatch: pytest.MonkeyPatch) -> None:
    subs = addon("subs", "subtitles")
    big = SRT.encode() + b" " * addons.SUBTITLE_BYTES
    near = "http://router/admin"
    asked = fetching(monkeypatch, {
        "https://f.example/a": Answer(302, to="/b"),
        "https://f.example/b": Answer(body=SRT.encode()),
        "https://f.example/big": Answer(body=big),
        "https://f.example/gone": Answer(404, body=SRT.encode()),
        "https://f.example/near": Answer(302, to=near),
        "https://f.example/round": Answer(302, to="/round"),
    })  # fmt: skip
    assert addons.subtitle_text(subs, "https://f.example/a", ENGLISH) == {
        "text": SRT,
        "form": "srt",
    }
    unfetched = "couldn't be fetched"
    for page, words in [("big", "too big"), ("gone", unfetched), ("near", unfetched),
                        ("round", unfetched)]:  # fmt: skip
        with pytest.raises(addons.AddonError, match=words):
            addons.subtitle_text(subs, f"https://f.example/{page}", ENGLISH)
    assert near not in asked  # sent on to the home network: not followed


def test_one_that_trickles_in_is_let_go_of(monkeypatch: pytest.MonkeyPatch) -> None:
    fetching(monkeypatch, {"https://f.example/a": Answer(body=SRT.encode())})
    clock = iter([0.0, addons.SUBTITLE_TIMEOUT_S + 1])
    monkeypatch.setattr(time, "monotonic", lambda: next(clock))
    with pytest.raises(addons.AddonError, match="too long"):
        addons.subtitle_text(addon("subs", "subtitles"), "https://f.example/a", ENGLISH)


def test_a_name_that_leads_home_is_never_asked(monkeypatch: pytest.MonkeyPatch) -> None:
    """A name on the internet can be given any address: the router's, or this computer's."""
    subs = addon("subs", "subtitles")
    asked = fetching(monkeypatch, {
        "https://f.example/a": Answer(302, to="https://sly.example/admin"),
        "https://f.example/gone": Answer(302, to="https://nowhere.example/a"),
        "https://sly.example/admin": Answer(body=SRT.encode()),
        "https://both.example/a": Answer(body=SRT.encode()),
        "https://subs.example/a": Answer(body=SRT.encode()),
    })  # fmt: skip
    near, far = str(ipaddress.IPv4Address(0xC0A80001)), str(ipaddress.IPv4Address(0x08080808))
    leads = {"f.example": [far], "sly.example": [near], "both.example": [far, near],
             "subs.example": [near]}  # fmt: skip

    def looked_up(host: str, port: object, **_: object) -> list[Any]:
        if host not in leads:
            raise OSError("no such name")
        return [(2, 1, 6, "", (address, 0)) for address in leads[host]]

    monkeypatch.setattr(addons.socket, "getaddrinfo", looked_up)
    for url in ("https://sly.example/admin", "https://f.example/a", "https://both.example/a",
                "https://f.example/gone"):  # fmt: skip
        with pytest.raises(addons.AddonError, match="couldn't be fetched"):
            addons.subtitle_text(subs, url, ENGLISH)
    assert asked == ["https://f.example/a", "https://f.example/gone"]
    # Where the add-on itself is, its files may be too.
    assert addons.subtitle_text(subs, "https://subs.example/a", ENGLISH)["form"] == "srt"


class Trickling(BaseHTTPRequestHandler):
    """Sends a file two bytes at a time, or (`/head`) its headers a line at a time."""

    protocol_version = "HTTP/1.1"

    def do_GET(self) -> None:
        self.send_response(200)
        self.flush_headers()
        if self.path != "/head":
            self.send_header("Content-Length", str(len(SRT.encode())))
            self.end_headers()
        body = SRT.encode()
        try:
            for at in range(0, len(body), 2):
                if self.path == "/head":
                    self.wfile.write(b"X-More: %d\r\n" % at)
                else:
                    self.wfile.write(body[at : at + 2])
                self.wfile.flush()
                if self.path != "/quick":
                    time.sleep(0.1)
        except OSError:
            pass  # the engine hung up

    def log_message(self, *_: object) -> None: ...


@pytest.fixture
def trickling(monkeypatch: pytest.MonkeyPatch) -> Iterator[str]:
    server = ThreadingHTTPServer((str(ipaddress.IPv4Address(0x7F000001)), 0), Trickling)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    monkeypatch.delenv("MUSICORG_REPLAY_DIR")
    yield f"http://{server.server_address[0]}:{server.server_port}"
    server.shutdown()
    server.server_close()


@pytest.mark.parametrize("page", ["a", "head"])
def test_one_that_trickles_in_is_waited_for_no_longer_than_that(
    page: str, trickling: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    """2026-12-25: 64 KB of it was waited for before the time was looked at."""
    subs = addon("subs", "subtitles") | {"base": trickling}
    assert addons.subtitle_text(subs, f"{trickling}/quick", ENGLISH) == {"text": SRT, "form": "srt"}
    monkeypatch.setattr(addons, "SUBTITLE_TIMEOUT_S", 1.0)
    began = time.monotonic()
    with pytest.raises(addons.AddonError, match="too long"):
        addons.subtitle_text(subs, f"{trickling}/{page}", ENGLISH)
    assert time.monotonic() - began < 2.5


def test_the_network_is_never_reached_in_tests() -> None:
    with pytest.raises(ReplayMissError):
        addons.subtitle_text(addon("subs", "subtitles"), "https://f.example/a", ENGLISH)


# ---- what's made of the file ----------------------------------------------------------------


def test_the_three_forms_and_how_each_begins() -> None:
    vtt = "WEBVTT\n\n00:01.000 --> 00:02.000\nHello.\n"
    ass = ("[Script Info]\nTitle: x\n\n[Fonts]\nfontname: a.ttf\nABC\n\n[Events]\n"
           "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Hello.\n")  # fmt: skip
    assert subtitles.read(SRT.encode(), ["en"]) == (SRT, "srt")
    assert subtitles.read(b"\xef\xbb\xbf" + vtt.replace("\n", "\r\n").encode(), ["en"]) == (
        vtt,
        "vtt",
    )
    text, form = subtitles.read(("; made by x\n" + ass).encode(), ["en"])
    assert form == "ass" and text.startswith("[Script Info]") and "Hello." in text
    assert "fontname" not in text  # a file inside it is never handed on


@pytest.mark.parametrize("first", [
    "# mpv EDL v0\n/etc/hosts\n", "#EXTM3U\nhttp://files.example/x\n", "Made by somebody\n\n",
    "\x00\x00", "[playlist]\nFile1=/etc/hosts\n",
])  # fmt: skip
def test_what_stands_before_the_first_line_is_never_handed_on(first: str) -> None:
    """mpv works out what it's given by how it begins: a playlist or an EDL names files to open."""
    text, form = subtitles.read((first + SRT).encode(), ["en"])
    assert (text, form) == (SRT, "srt")


@pytest.mark.parametrize("raw", [
    b"", b"not subtitles", b"<!DOCTYPE html><html>" + SRT.encode(), b"PK\x03\x04" + bytes(400),
    b"\x1f\x8b\x08" + bytes(range(256)), b"{0}{25}MicroDVD", b"WEBVTT\n\nno times",
    b"[Script Info]\nno lines", bytes(range(256)) * 50,
])  # fmt: skip
def test_anything_else_is_let_go_of_with_a_plain_sentence(raw: bytes) -> None:
    with pytest.raises(UserError, match="aren't in a form the player reads"):
        subtitles.read(raw, ["en"])


@pytest.mark.parametrize(("words", "encoding", "language"), [
    ("It's a café.", "utf-8", "en"), ("It's a café.", "cp1252", "en"),
    ("Café “chaud”", "utf-16", "fr"), ("Café", "utf-16-le", "fr"), ("Café", "utf-16-be", "fr"),
    ("Zażółć gęślą jaźń", "cp1250", "pl"), ("Привет, мир", "cp1251", "ru"),
    ("Καλημέρα", "cp1253", "el"), ("Günaydın şeker", "cp1254", "tr"), ("こんにちは", "cp932", "ja"),
    ("안녕하세요", "cp949", "ko"), ("你好，世界", "gb18030", "zh"), ("你好，世界", "utf-8", "zh"),
])  # fmt: skip
def test_how_it_is_written_is_worked_out(words: str, encoding: str, language: str) -> None:
    text = SRT.replace("It's a café.", words)
    assert subtitles.read(text.encode(encoding), [language, "x"])[0] == text


def test_a_slip_in_unicode_does_not_make_the_rest_rubbish() -> None:
    raw = SRT.replace("Yes.", "Où ça ? Là-bas, à l'étage.").encode().replace("ç".encode(), b"\xc3")
    text, _ = subtitles.read(raw, ["fr"])
    assert "café" in text and "étage" in text


# ---- what the app asks ----------------------------------------------------------------------


@pytest.fixture
def server(monkeypatch: pytest.MonkeyPatch) -> rpc.Server:
    plain, kept_apart = addon("subs", "subtitles"), addon("apart", "subtitles") | {"adult": True}
    monkeypatch.setattr(addons, "listed", lambda: [kept_apart, plain])
    return rpc.Server(io.BytesIO(), rpc.Writer(io.BytesIO()))


def test_an_add_on_for_adults_only_is_never_asked(
    server: rpc.Server, answers: dict[str, Any]
) -> None:
    answers |= {"subs": said("eng"), "apart": said("eng")}
    asked = {"type": "movie", "id": "tt1", "languages": ENGLISH}
    assert [one["addon"] for one in server.addon_subtitles(asked)["subtitles"]] == ["subs"]
    assert len(answers["asked"]) == 1
    [apart] = [one["id"] for one in addons.listed() if one.get("adult")]
    with pytest.raises(rpc.RpcError):
        server.addon_subtitle_text(
            {"addon_id": apart, "url": "https://f.example/a", "languages": ENGLISH}
        )
    with pytest.raises(rpc.RpcError):
        server.addon_subtitles(asked | {"languages": []})


def test_they_never_hold_up_the_app_s_other_requests() -> None:
    assert {"addon.subtitles", "addon.subtitle_text"} <= rpc.SLOW_METHODS
