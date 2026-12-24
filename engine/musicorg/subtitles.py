"""A subtitles file from an add-on, made into text the app can hand to its film player.

The owner, 2026-12-24, "All ten", to: "All: subtitles from your plugins when a film has none.
Your plugins would be told which film it is." The asking and the fetching are `addons`'; this
is what's done with the bytes that come back. They're a stranger's: `read` gives text that's
surely subtitles, in one of three forms the player reads (SRT, WebVTT, ASS), or says plainly
that it can't.

**The text always begins as subtitles do**, whatever stood before it in the file: with SRT's
first number or time, `WEBVTT` or `[Script Info]`. The player works out what it's handed by how
it begins, and it knows other things that are only text (a playlist, mpv's own EDL) and that
name files and addresses to open. Nothing handed on here can be taken for one.

Nothing is written anywhere: it's bytes in, text out.
"""

from __future__ import annotations

import re

from musicorg.errors import UserError

FORMS = ("srt", "vtt", "ass")

# What subtitles that aren't Unicode were most likely written in, by language: Windows' own
# code page for it, where most were made. Any other language: Western European.
_CODE_PAGES = {
    "cp1250": ("cs", "hu", "pl", "ro", "sk", "sl", "hr"),
    "cp1251": ("ru", "uk", "bg", "sr"),
    "cp1253": ("el",),
    "cp1254": ("tr",),
    "cp1255": ("he",),
    "cp1256": ("ar", "fa"),
    "cp1257": ("et", "lt", "lv"),
    "cp1258": ("vi",),
    "cp874": ("th",),
    "cp932": ("ja",),
    "cp949": ("ko",),
    "gb18030": ("zh",),
}
_WESTERN = "cp1252"
_MARKS = (  # a file that says itself what it's written in (UTF-32's begins like UTF-16's)
    (b"\xef\xbb\xbf", "utf-8"),
    (b"\xff\xfe\x00\x00", "utf-32-le"),
    (b"\x00\x00\xfe\xff", "utf-32-be"),
    (b"\xff\xfe", "utf-16-le"),
    (b"\xfe\xff", "utf-16-be"),
)
_TIME = r"\d{1,3}:\d{1,2}:\d{1,2}[,.:]\d{1,3}"
_SRT_START = re.compile(rf"^(?:[ \t]*\d+[ \t]*\n)?[ \t]*{_TIME}[ \t]*-->[ \t]*{_TIME}", re.M)
_VTT_TIME = re.compile(r"^[ \t]*(?:\d+:)?\d{1,2}:\d{1,2}\.\d{1,3}[ \t]*-->", re.M)
_ASS_START = re.compile(r"^\[Script Info\]", re.M | re.I)
_ASS_LINE = re.compile(r"^Dialogue:", re.M | re.I)
_ASS_SECTION = re.compile(r"^\[[^\]\n]+\][ \t]*$", re.M)
# Files inside an ASS file (fonts, pictures): the player would open them.
_ASS_FILES = ("[fonts]", "[graphics]")
# What's never in a line of subtitles, and would be a sign that it isn't text at all.
_CONTROL = re.compile("[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")


def read(raw: bytes, languages: list[str]) -> tuple[str, str]:
    """The text of a subtitles file and its form (one of `FORMS`). `languages`: the codes of
    the language it's in, for a file that doesn't say how it's written."""
    text = _CONTROL.sub("", _decoded(raw, languages).replace("\r\n", "\n").replace("\r", "\n"))
    text = text.lstrip("\ufeff \t\n")
    if text.startswith("WEBVTT") and _VTT_TIME.search(text):
        return text, "vtt"
    ass = _ASS_START.search(text)
    if ass is not None and _ASS_LINE.search(text, ass.start()):
        return _without_files(text[ass.start() :]), "ass"
    srt = _SRT_START.search(text)
    # A web page (an error, a sign-in) is never read, whatever is in it.
    if srt is not None and not re.match(r"<(?:!doctype|html|head|\?xml)", text, re.I):
        return text[srt.start() :].lstrip(" \t"), "srt"
    raise UserError("That add-on's subtitles aren't in a form the player reads.")


def _decoded(raw: bytes, languages: list[str]) -> str:
    """The bytes as text, in the encoding they're surely or most likely in."""
    for mark, encoding in _MARKS:
        if raw.startswith(mark):
            return raw[len(mark) :].decode(encoding, errors="replace")
    # UTF-16 that doesn't say so: every other byte of a plain letter, number or space is nothing.
    start = raw[:4000]
    if len(start) >= 8 and start.count(0) > len(start) // 4:
        big = start[::2].count(0) > start[1::2].count(0)
        return raw.decode("utf-16-be" if big else "utf-16-le", errors="replace")
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        pass
    # UTF-8 with a slip in it (a line cut in two): most of what isn't plain ASCII still reads.
    slipped = raw.decode("utf-8", errors="replace")
    wrong = slipped.count("\ufffd")
    if sum(1 for one in slipped if one > "\x7f") - wrong > wrong:
        return slipped
    page = next(
        (page for page, known in _CODE_PAGES.items() if any(one in known for one in languages)),
        _WESTERN,
    )
    if page == "gb18030":  # Chinese is written in either of two
        for one in (page, "big5"):
            try:
                return raw.decode(one)
            except UnicodeDecodeError:
                continue
    return raw.decode(page, errors="replace")


def _without_files(text: str) -> str:
    """An ASS file without the fonts and pictures put inside it."""
    heads = list(_ASS_SECTION.finditer(text))
    if not heads:
        return text
    kept = [text[: heads[0].start()]]
    for n, head in enumerate(heads):
        end = heads[n + 1].start() if n + 1 < len(heads) else len(text)
        if head.group().strip().lower() not in _ASS_FILES:
            kept.append(text[head.start() : end])
    return "".join(kept)
