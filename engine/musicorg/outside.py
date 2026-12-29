"""What comes from outside (a plugin's answer, a website's, a link the owner pasted), made safe to
read (2026-12-29). Nothing outside keeps to the shape it should: a word where a list belongs, an
address that isn't one, a number no computer can hold. One of those in a plugin's answer lost
everybody's, and a link pasted with a bracket in it was answered with Python's own words."""

from __future__ import annotations

import json
import math
import re
from collections.abc import Callable
from typing import Any
from urllib.parse import SplitResult, urlsplit


def a_list(value: Any) -> list[Any]:
    """A list, or an empty one for anything that isn't."""
    return value if isinstance(value, list) else []


def whole_number(text: Any) -> int | None:
    """A whole number written in plain digits, or None. (`isdigit` takes "²" too, which isn't.)"""
    if not isinstance(text, str) or not re.fullmatch(r"\s*[0-9]{1,15}\s*", text):
        return None
    return int(text)


def a_whole_number(value: Any) -> int | None:
    """A whole number given as one, or written in plain digits; None for anything else, one too
    big for the app to hold included."""
    if isinstance(value, bool) or not isinstance(value, int):
        return whole_number(value)
    return value if abs(value) < 10**15 else None


def words(value: Any) -> str:
    """What's said, without the spaces round it; nothing at all for anything that isn't words."""
    return value.strip() if isinstance(value, str) else ""


def whole_seconds(milliseconds: Any) -> int | None:
    """A length given in thousandths of a second, in whole seconds; None for no length at all."""
    if isinstance(milliseconds, bool) or not isinstance(milliseconds, int | float):
        return None
    if not 0 < milliseconds < 1e15:
        return None
    return round(milliseconds / 1000)


def split_url(address: str) -> SplitResult:
    """An address in its parts; every part is empty for one that can't be read ("https://[abc"),
    so it's refused as any address that isn't a web one is."""
    try:
        return urlsplit(address)
    except ValueError:
        return SplitResult("", "", "", "", "")


def sayable(value: Any) -> Any:
    """An answer with every number JSON has no word for (infinity, not a number) as None: the app
    can't read a line with one in it, and lost the whole answer."""
    if isinstance(value, float):
        return value if math.isfinite(value) else None
    if isinstance(value, dict):
        return {key: sayable(one) for key, one in value.items()}
    if isinstance(value, list | tuple):
        return [sayable(one) for one in value]
    return value


def as_json(value: Any, *, default: Callable[[Any], Any] | None = None) -> bytes:
    """An answer as JSON in UTF-8, for the app or a paired device: always one they can read, and
    always one that can be written. A number JSON has no word for is None in it, and half an emoji
    (a plugin that cuts its words at so many characters sends one) is a "?"."""
    try:
        said = json.dumps(value, ensure_ascii=False, default=default, allow_nan=False)
    except ValueError:
        said = json.dumps(sayable(value), ensure_ascii=False, default=default)
    return said.encode("utf-8", "replace")


def whole_words(value: Any) -> Any:
    """What was read from JSON with half an emoji in its words as a "?": such words can't be written
    to a file, to the library's records or in an answer."""
    return json.loads(as_json(value))


def from_json(data: bytes) -> Any:
    """What a device sent, read from JSON, its words whole (`whole_words`). ValueError when it isn't
    JSON. (Half an emoji can only come written as an escape, "\\ud83d".)"""
    value = json.loads(data)
    return whole_words(value) if re.search(rb"\\u[dD]", data) else value
