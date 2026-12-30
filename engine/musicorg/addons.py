"""Add-ons: where the app's movies and channels are listed (the owner, 2026-10-07).

An add-on is a small web service that follows the Stremio add-on protocol. It starts
from one address, its manifest, and from there answers four kinds of question:

- **catalog**: a list to browse (films, channels), sometimes with a search, a genre
  and more pages;
- **meta**: one film's or channel's details (and a channel's videos);
- **stream**: where a film can be played from;
- **subtitles** (2026-12-24): subtitles for a film, each a file at an address of its own.

Every address is built the same way:

    {base}/{resource}/{type}/{id}.json
    {base}/{resource}/{type}/{id}/{extra}.json      extra: key=value&key=value

where `base` is the manifest's address without its last `/manifest.json`.

This module only reads: it asks an add-on a question and tidies the answer. It plays
nothing, downloads nothing and writes nothing (the list of add-ons is kept by
`config`). It is the only module that talks to add-ons. Before asking, it checks the
manifest says the add-on answers that question, so nothing pointless is sent; and an
add-on that's slow or broken is skipped with a plain reason, because they often are.

Checked live on 2026-10-07 against the three add-ons the app starts with:

- Cinemeta (`v3-cinemeta.strem.io`): catalog and meta for `movie` and `series`, ids
  `tt…`. A meta has `name`, `poster`, `background`, `logo`, `description`, `runtime`
  ("68 min"), `releaseInfo` or `year`, `imdbRating` (text), `genres` (older: `genre`),
  `cast`, `director`, `trailerStreams` (`ytId`). No streams.
- the channels add-on (`v3-channels.strem.io`): catalog and meta for `channel`, ids
  `yt_id:<channel>`. Catalog `top` takes `genre` (Gaming, News & Politics, Sports, …)
  and `search`; its search answered HTTP 500 that day. A channel's meta has `videos`,
  each `{id: "yt_id:<channel>:<video>", title, thumbnail, released}`: the video's own
  id is the last part. No streams: a video is played by its id.
- Anime Kitsu (`anime-kitsu.strem.fun`, 2026-10-08): catalog and meta, no streams. Its
  catalogs are type `anime` (trending, top airing, most popular, highest rated, …, by
  `genre` and `skip`); what's in them is `series` or `movie` with ids `kitsu:<n>`, and a
  series' meta has `videos` with `season` and `episode` like any other. It answers 403
  to a request that doesn't name the program asking.
- Public Domain Movies (`caching.stremio.net/publicdomainmovies.now.sh`): catalog
  (with `skip` and `search`) and stream for `movie`. A stream there is a torrent:
  `{infoHash, fileIdx, name: "1080p", title: "💾 859.37 MB"}`.

**What's read of a way to play is what the protocol has** (the owner's choice,
2026-10-11): which kind it is, its name and title, the quality and the size they say
(`quality_of`, `size_of`), and for a torrent its hash, which file, and its trackers. The
protocol has no field for how many have a torrent (seeds, peers), and none is read from
an add-on: the engine counts those itself once the film is opened (`torrent.status`).
No other shape of answer is read. A list of torrents under another name, as sites for
pirated films publish their own, isn't an add-on's answer, and nothing here is made
for one (CLAUDE.md: no add-on for pirated films is built in, tuned for or tested
against).

In replay mode (`MUSICORG_REPLAY_DIR`, every test) the network is never reached:
`_http` refuses.
"""

from __future__ import annotations

import hashlib
import ipaddress
import logging
import math
import os
import re
import socket
import threading
import time
from collections.abc import Callable, Collection, Iterable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from typing import Any
from urllib.parse import quote, urljoin, urlsplit

from musicorg import costs, subtitles
from musicorg.errors import ReplayMissError, UserError
from musicorg.outside import a_list, a_whole_number, split_url

log = logging.getLogger(__name__)

TIMEOUT_S = 8
# One that took too long is given only this long for the next few minutes (2026-12-24): one
# plugin that was down added eight seconds to every title's page.
SLOW_TIMEOUT_S = 2
SLOW_FOR_S = 300.0
STARTING_AGAIN_S = 300.0  # one of the app's own that couldn't be read is asked again after this
REPLAY_ENV = "MUSICORG_REPLAY_DIR"
MANIFEST = "/manifest.json"
INFO_HASH = re.compile(r"[0-9a-fA-F]{40}")
USER_AGENT = "musicorg"
YOUTUBE_ID = re.compile(r"[A-Za-z0-9_-]{11}")

# The add-ons the app starts with: the film details Stremio itself publishes, its
# channels list, films whose copyright has run out and, at the owner's word on
# 2026-10-08, Anime Kitsu: lists and details of anime (type `anime`, ids `kitsu:…`), with
# nothing to play. The owner adds others by their address.
STARTING = (
    "https://v3-cinemeta.strem.io/manifest.json",
    "https://v3-channels.strem.io/manifest.json",
    "https://caching.stremio.net/publicdomainmovies.now.sh/manifest.json",
    "https://anime-kitsu.strem.fun/manifest.json",
)
# What each of them has lists of, for saying which lists may be missing while it hasn't been read.
STARTING_KINDS = {
    STARTING[0]: ("movie", "series"),
    STARTING[1]: ("channel",),
    STARTING[2]: ("movie",),
    STARTING[3]: ("anime",),
}
# The ones every list kept before "offered" was written down had already been given.
FIRST_STARTING = STARTING[:3]
# Genres an add-on may offer that the app's lists don't: this is a family's app, with
# children's profiles, and these are for adults only.
ADULT_GENRES = frozenset({"hentai", "ecchi", "yaoi", "yuri", "doujinshi"})


class AddonError(UserError):
    """An add-on said no, gave something unreadable, or couldn't be reached. The
    message is for the owner."""

    # It did answer, if only to say no (an HTTP 4xx, as an add-on that hasn't what was
    # asked for gives): it's there, and hasn't gone quiet.
    answered = False
    # What it answered was that it has none (an HTTP 404 or 410), as the video apps take it.
    has_none = False
    # It was given only the short time (`SLOW_TIMEOUT_S`), and that wasn't enough: neither an
    # answer nor a silence of its own.
    hurried = False


# ---- the only place the network is reached -----------------------------------------------


def _http(url: str) -> Any:
    """One question to an add-on: its JSON answer."""
    if os.environ.get(REPLAY_ENV):
        raise ReplayMissError("Replay mode: add-ons are never reached. Stand in for addons._http.")
    import requests

    host = urlsplit(url).hostname or "the add-on"
    slow = time.monotonic() < _slow_until.get(host, 0.0)
    timeout = SLOW_TIMEOUT_S if slow else TIMEOUT_S
    # Named for what it is: some add-ons turn away a program that doesn't say
    # (Anime Kitsu answered 403 to the library's own name, 2026-10-08).
    headers = {"User-Agent": USER_AGENT}
    costs.count(costs.QUESTIONS)
    try:
        try:
            response = _session().get(url, timeout=timeout, headers=headers)
        except requests.exceptions.ConnectionError as exc:
            if isinstance(exc, requests.exceptions.Timeout):
                raise
            # A connection kept open that the add-on has since closed: asked once more, afresh.
            response = _session().get(url, timeout=timeout, headers=headers)
    except requests.exceptions.Timeout:
        if not slow:  # (not made longer by the short time not being enough: it's asked in full
            _slow_until[host] = time.monotonic() + SLOW_FOR_S  # again once these have passed)
        late = AddonError(f"{host} took too long to answer.")
        late.hurried = slow
        raise late from None
    except requests.exceptions.RequestException:
        raise AddonError(f"{host} couldn't be reached.") from None
    _slow_until.pop(host, None)
    if response.status_code != 200:
        refused = AddonError(f"{host} answered with an error (HTTP {response.status_code}).")
        refused.answered = 400 <= response.status_code < 500
        refused.has_none = response.status_code in (404, 410)
        raise refused
    try:
        return response.json()
    except ValueError:
        raise AddonError(f"{host} gave an answer that can't be read.") from None


_slow_until: dict[str, float] = {}  # the hosts that took too long, and until when that counts


def ask_in_full() -> None:
    """Every add-on is given its whole time at the next question (2026-12-28): the owner pressed
    Try Again. Given only the short time, one that needs three seconds just now failed at every
    press until its five minutes had passed."""
    _slow_until.clear()


_kept_lock = threading.Lock()
_kept_session: Any = None


def _session() -> Any:
    """The connections to add-ons, kept open between questions (made the first time;
    2026-11-11: a list by two genres asks an add-on for eight pages at once, a batch after a
    batch, and a new connection each time costs a few tenths of a second, as TMDB's did).
    No cookie is kept or sent: none ever was from one question to the next."""
    global _kept_session
    with _kept_lock:
        if _kept_session is None:
            from http.cookiejar import DefaultCookiePolicy

            import requests
            from requests.adapters import HTTPAdapter

            made = requests.Session()
            made.cookies.set_policy(DefaultCookiePolicy(allowed_domains=[]))
            # Room for a batch of pages of one add-on, and every add-on asked about a film at
            # once (`ADDONS_AT_ONCE`), each kept connected.
            kept = HTTPAdapter(pool_connections=ADDONS_AT_ONCE, pool_maxsize=ALSO_AT_ONCE * 2)
            made.mount("https://", kept)
            made.mount("http://", kept)
            _kept_session = made
        return _kept_session


# Add-ons asked at once about one title's ways to play, or for one search (2026-12-23: they
# were asked one after another, so the wait was every add-on's time added up).
ADDONS_AT_ONCE = 16


def _at_once(
    addons: list[Any], ask: Callable[[Any], Any], heard: Callable[[int, Any], None] | None = None
) -> list[Any]:
    """`ask` of each at once, the answers in the list's order, never the order they came in:
    an add-on's AddonError is its answer; anything else wrong (replay mode's miss) is raised,
    as it was when they were asked in turn. `heard` is given each as it comes: its place in
    the list, and the answer; all of them before this returns."""

    def one(place: int, addon: Any) -> Any:
        try:
            answer = ask(addon)
        except AddonError as exc:
            answer = exc
        if heard is not None:
            heard(place, answer)
        return answer

    if len(addons) <= 1:
        return [one(place, addon) for place, addon in enumerate(addons)]
    at_once = min(len(addons), ADDONS_AT_ONCE)
    with ThreadPoolExecutor(max_workers=at_once, thread_name_prefix="addons") as pool:
        return list(pool.map(one, range(len(addons)), addons))


def _who_answered(
    asked: Iterable[tuple[dict[str, Any], AddonError | None]],
) -> list[dict[str, Any]]:
    """Each add-on asked, with what went wrong if it did, and whether it answered (2026-12-25),
    for the app to name one that has gone quiet. One that failed only in the short time it's
    given after taking too long is left out: the time before, in full, is what counted, and it's
    asked in full again a few minutes later."""
    return [
        {"addon_id": addon["id"], "answered": failed is None or failed.answered}
        for addon, failed in asked
        if failed is None or not failed.hurried
    ]


# ---- the manifest ------------------------------------------------------------------------


def manifest_address(text: str) -> str:
    """The address the owner pasted, as one that can be asked: `stremio://` becomes
    `https://`, and it has to end in `/manifest.json`."""
    address = text.strip()
    if not address:
        raise AddonError("Paste an add-on's address first.")
    if address.lower().startswith("stremio://"):
        address = "https://" + address[len("stremio://") :]
    url = split_url(address)
    if url.scheme not in ("http", "https") or not url.hostname:
        raise AddonError("An add-on's address starts with https:// (or stremio://).")
    if not url.path.endswith(MANIFEST):
        raise AddonError("An add-on's address ends in /manifest.json.")
    return address


def base_of(address: str) -> str:
    """Where an add-on's answers are: its manifest's address without the last
    `/manifest.json`. Some add-ons keep settings in the path, so nothing else is cut."""
    plain = address.split("?", 1)[0]
    return plain[: -len(MANIFEST)]


def _texts(value: Any) -> list[str]:
    return [v for v in value if isinstance(v, str)] if isinstance(value, list) else []


def _resources(raw: dict[str, Any]) -> list[dict[str, Any]]:
    """A manifest's resources in one shape. Each is a word ("stream") or an object
    (`{name, types, idPrefixes}`); a word takes the manifest's own types and prefixes."""
    types, prefixes = _texts(raw.get("types")), _texts(raw.get("idPrefixes"))
    found = []
    for entry in a_list(raw.get("resources")):
        if isinstance(entry, str):
            found.append({"name": entry, "types": types, "id_prefixes": prefixes})
        elif isinstance(entry, dict) and isinstance(entry.get("name"), str):
            found.append(
                {
                    "name": entry["name"],
                    "types": _texts(entry.get("types")) or types,
                    "id_prefixes": _texts(entry.get("idPrefixes")) or prefixes,
                }
            )
    return found


def _genres(value: Any) -> list[str]:
    """A list's choices as the app offers them: without the adults-only ones."""
    return [name for name in _texts(value) if name.strip().lower() not in ADULT_GENRES]


def _catalogs(raw: dict[str, Any], *, adult: bool = False) -> list[dict[str, Any]]:
    """`adult`: an add-on that's for adults only keeps every genre it offers; its lists
    are shown in one place, and never in a child's profile."""
    genres = _texts if adult else _genres
    found = []
    for entry in a_list(raw.get("catalogs")):
        if not isinstance(entry, dict):
            continue
        kind, catalog_id = entry.get("type"), entry.get("id")
        if not isinstance(kind, str) or not isinstance(catalog_id, str):
            continue
        extra = []
        for one in a_list(entry.get("extra")):
            if isinstance(one, dict) and isinstance(one.get("name"), str):
                extra.append(
                    {
                        "name": one["name"],
                        "required": one.get("isRequired") is True,
                        "options": genres(one.get("options")),
                    }
                )
        # Older manifests name what a catalog takes in other fields.
        named = {one["name"] for one in extra}
        for name in _texts(entry.get("extraSupported")):
            if name not in named:
                required = name in _texts(entry.get("extraRequired"))
                extra.append({"name": name, "required": required, "options": []})
        if "genre" not in {one["name"] for one in extra} and _texts(entry.get("genres")):
            extra.append({"name": "genre", "required": False, "options": genres(entry["genres"])})
        found.append(
            {
                "type": kind,
                "id": catalog_id,
                "name": entry.get("name") if isinstance(entry.get("name"), str) else None,
                "extra": extra,
            }
        )
    return found


def read_manifest(address: str, raw: Any) -> dict[str, Any]:
    """An add-on as the engine keeps it (docs/ENGINE_API.md → Addon), from its
    manifest. It must have an id, a name, a version, resources and types."""
    if not isinstance(raw, dict):
        raise AddonError("That address didn't give an add-on's manifest.")
    for key in ("id", "name", "version"):
        if not isinstance(raw.get(key), str) or not raw[key]:
            raise AddonError(f"That isn't an add-on's manifest: it has no {key}.")
    if not isinstance(raw.get("resources"), list) or not isinstance(raw.get("types"), list):
        raise AddonError("That isn't an add-on's manifest: it doesn't say what it offers.")
    description = raw.get("description")
    hints = raw.get("behaviorHints")
    adult = isinstance(hints, dict) and hints.get("adult") is True
    return {
        "id": raw["id"],
        "name": raw["name"],
        "version": raw["version"],
        "description": description if isinstance(description, str) else None,
        "address": address,
        "base": base_of(address),
        "types": _texts(raw["types"]),
        "resources": _resources(raw),
        "catalogs": _catalogs(raw, adult=adult),
        # For adults only, by its own word (`behaviorHints.adult`) or the owner's mark
        # (`mark_adult`): its lists are kept to one page, and out of a child's profile.
        "adult": adult,
    }


def load(text: str) -> dict[str, Any]:
    """The add-on at the address the owner pasted."""
    address = manifest_address(text)
    return read_manifest(address, _http(address))


# ---- what an add-on answers --------------------------------------------------------------


def supports(addon: dict[str, Any], resource: str, kind: str, item_id: str | None = None) -> bool:
    """Whether the manifest says this add-on answers `resource` for this type (and,
    given an id, for ids that start like it). Asked before every question."""
    for entry in addon.get("resources") or []:
        if entry.get("name") != resource or kind not in (entry.get("types") or []):
            continue
        prefixes = entry.get("id_prefixes") or []
        if item_id is None or not prefixes or any(item_id.startswith(p) for p in prefixes):
            return True
    return False


def _safe(part: str) -> str:
    return quote(part, safe="")


def build_url(
    base: str, resource: str, kind: str, item_id: str, extra: dict[str, str] | None = None
) -> str:
    """`{base}/{resource}/{type}/{id}[/{key=value&…}].json`, with each part made safe
    for an address."""
    parts = [base.rstrip("/"), _safe(resource), _safe(kind), quote(item_id, safe=":")]
    if extra:
        parts.append("&".join(f"{_safe(key)}={_safe(value)}" for key, value in extra.items()))
    return "/".join(parts) + ".json"


def _catalog_named(addon: dict[str, Any], kind: str, catalog_id: str) -> dict[str, Any]:
    for catalog in addon.get("catalogs") or []:
        if catalog.get("type") == kind and catalog.get("id") == catalog_id:
            return catalog
    raise AddonError(f"{addon.get('name', 'That add-on')} has no such list.")


# A list by two genres (2026-11-11): pages of EACH genre's list read at most for one answer
# (400 titles at Cinemeta's 50 a page), how many pages are asked for at once (a batch takes
# about as long as its slowest page: two to four seconds from Cinemeta for one it hasn't been
# asked for lately), and how long to wait before asking a page that failed a second time.
ALSO_PAGES = 8
ALSO_AT_ONCE = 8
ALSO_RETRY_S = 0.5


def catalog(
    addon: dict[str, Any],
    kind: str,
    catalog_id: str,
    *,
    search: str | None = None,
    genre: str | None = None,
    skip: int = 0,
    also: list[str] | None = None,
    reading: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """One page of a list: `{items: [Item], more, next_skip, reading}`. `search`, `genre`
    and `skip` are sent only when the catalog says it takes them; asking for one it doesn't
    take is the caller's mistake and is refused, not quietly dropped. `next_skip` is the
    `skip` that gives the page after this one.

    `also` (the owner, 2026-10-08: "documentary and crime") keeps only what's tagged
    with every one of those genres as well (`_by_genres`). The page after is asked with
    the answer's `next_skip` and `reading`; a list by one genre answers `reading: None`."""
    wanted_too = [g.strip() for g in also or [] if isinstance(g, str) and g.strip()]
    if wanted_too:
        if not genre:
            raise AddonError("Choose a first genre before adding another.")
        genres = [genre, *wanted_too]
        return _by_genres(
            addon, kind, catalog_id, search=search, genres=genres, skip=skip, reading=reading
        )
    if not supports(addon, "catalog", kind):
        raise AddonError(f"{addon.get('name', 'That add-on')} has no lists of that kind.")
    wanted = _catalog_named(addon, kind, catalog_id)
    takes = {one["name"]: one for one in wanted["extra"]}
    asked = {
        "search": (search or "").strip() or None,
        "genre": genre,
        "skip": str(skip) if skip else None,
    }
    extra = {}
    for name, value in asked.items():
        if value is None:
            if takes.get(name, {}).get("required"):
                raise AddonError(f"That list needs a {name}.")
            continue
        if name not in takes:
            raise AddonError(f"That list can't be asked by {name}.")
        extra[name] = value
    raw = _http(build_url(addon["base"], "catalog", kind, catalog_id, extra))
    metas = raw.get("metas") if isinstance(raw, dict) else None
    if not isinstance(metas, list):
        raise AddonError(f"{addon.get('name', 'The add-on')} gave a list that can't be read.")
    items = [item for item in (_item(meta, kind) for meta in metas) if item is not None]
    # An add-on saying there's more is believed. One saying there's no more isn't taken at its
    # word (2026-11-09: Cinemeta's Popular said so on its first page of 48, with more pages
    # after it saying "more", and every Finder's Popular ended there; a child saw the three
    # G and PG films among the 48): a page with something on it may have another after it, if
    # the list has pages at all, and the app stops at a page with nothing new on it.
    said = raw.get("hasMore")
    more = True if said is True else bool(items) and "skip" in takes
    return {"items": items, "more": more, "next_skip": skip + len(metas), "reading": None}


@dataclass
class _Lane:
    """One genre's list as it's read for a list by two genres, during one answer."""

    genre: str
    next: int  # the next page not read yet
    step: int  # titles a page (nought until a page has come)
    found: list[dict[str, Any]] = field(default_factory=list)
    seen: set[str] = field(default_factory=set)
    read: int = 0
    ended: bool = False
    failure: AddonError | None = None


def _by_genres(
    addon: dict[str, Any],
    kind: str,
    catalog_id: str,
    *,
    search: str | None,
    genres: list[str],
    skip: int,
    reading: dict[str, Any] | None,
) -> dict[str, Any]:
    """A list by two genres or more (the owner, 2026-10-08: "documentary and crime"; made
    quick 2026-11-11, after Crime + Documentary in Series took 10 to 40 seconds to show its
    first few, and stopped for good when one page was slower than the add-on's time limit).
    An add-on can be asked for one genre at a time, so one genre's list is read and only
    what has every other genre too is kept.

    - Which list: the one with the pair near its top. Cinemeta's Crime list had no
      documentary in its first 200 series, while its Documentary list's first page had ten
      crime series. So at first each genre's list is read side by side, and once one has
      something with every genre, only that one is read (`reading` says which, for the
      pages after).
    - Pages are asked for `ALSO_AT_ONCE` at a time, `step` apart, not one after another
      (a page Cinemeta hasn't been asked for lately takes two to four seconds).
    - What's found is answered as soon as there's any, not after a screenful.
    - A page that fails is asked again once; if it fails again, what's found so far is
      still answered, and the next answer begins at that page. (One page slower than the
      add-on's time limit used to lose the whole answer.) Nothing found and a page failed:
      that failure is raised.
    - `ALSO_PAGES` of each list read with nothing in them: answered empty, with `more`
      (the app stops there and offers to look further down). The lists' end: `more` is
      false, so a pair with nothing says so instead of looking for ever."""
    if not supports(addon, "catalog", kind):
        raise AddonError(f"{addon.get('name', 'That add-on')} has no lists of that kind.")
    listing = _catalog_named(addon, kind, catalog_id)
    takes = {one["name"]: one for one in listing["extra"]}
    if "genre" not in takes:
        raise AddonError("That list can't be asked by genre.")
    paged = "skip" in takes
    offered = {name.casefold() for name in takes["genre"].get("options") or []}
    wanted = {name.casefold() for name in genres}
    step = reading["step"] if reading else 0
    if reading and reading.get("genre"):
        lanes = [_Lane(reading["genre"], skip, step)]
    else:
        # The first genre's own list, and each other genre's that the list offers.
        names: list[str] = []
        for name in genres:
            if any(had.casefold() == name.casefold() for had in names):
                continue
            if not names or not offered or name.casefold() in offered:
                names.append(name)
        lanes = [_Lane(name, skip, step) for name in names]

    with ThreadPoolExecutor(max_workers=ALSO_AT_ONCE) as pool:
        while not any(lane.found for lane in lanes):
            # The pages to ask now: one of a list until its page size is known, then up to
            # `ALSO_AT_ONCE`, taken in turn from each list still being read.
            asks: list[tuple[int, int]] = []  # (which list, its skip)
            planned = [(lane.next, 0) for lane in lanes]
            adding = True
            while adding and len(asks) < ALSO_AT_ONCE:
                adding = False
                for index, lane in enumerate(lanes):
                    if len(asks) >= ALSO_AT_ONCE:
                        break
                    at, count = planned[index]
                    if (
                        lane.ended
                        or lane.failure is not None
                        or lane.read + count >= ALSO_PAGES
                        or (count > 0 and not (lane.step > 0 and paged))
                        or (lane.read > 0 and not paged)
                    ):
                        continue
                    asks.append((index, at))
                    planned[index] = (at + lane.step, count + 1)
                    adding = True
            if not asks:
                break
            asked = [
                pool.submit(_page_tried, addon, kind, catalog_id, search, lanes[index].genre, at)
                for index, at in asks
            ]
            answers = [one.result() for one in asked]
            # Every list of one add-on's catalog has the same page size: the biggest page seen.
            biggest = max(
                [lane.step for lane in lanes]
                + [
                    answer["next_skip"] - at
                    for (_, at), answer in zip(asks, answers, strict=True)
                    if not isinstance(answer, AddonError)
                ]
            )
            for index, lane in enumerate(lanes):
                for (which, at), answer in zip(asks, answers, strict=True):
                    if which != index:
                        continue
                    if lane.ended or lane.failure is not None:
                        break
                    if isinstance(answer, AddonError):
                        lane.failure = answer
                        continue
                    lane.read += 1
                    lane.step = max(biggest, 1)
                    lane.next = at + lane.step
                    # In a genre's own list counts as that genre (the add-on put it there,
                    # though it may not say so in its genres); every other genre is looked for.
                    others = wanted - {lane.genre.casefold()}
                    for item in answer["items"]:
                        if item["id"] in lane.seen:
                            continue
                        lane.seen.add(item["id"])
                        if others <= {have.casefold() for have in item["genres"]}:
                            lane.found.append(item)
                    if not answer["items"] or not answer["more"]:
                        lane.ended = True

    # Something found: the list with the most (the first genre's, if they're even) is the one
    # read from now on.
    kept = max(lanes, key=lambda lane: len(lane.found))  # (max keeps the first of equals)
    if kept.found:
        return {
            "items": kept.found,
            "more": not kept.ended,
            "next_skip": kept.next,
            "reading": {"genre": kept.genre, "step": kept.step},
        }
    failed = next((lane.failure for lane in lanes if lane.failure is not None), None)
    if failed is not None:
        raise failed
    # Nothing yet: the lists not at their end are read further down by the next answer, side
    # by side while there are two. (They're the same catalog, read as far.)
    going = [lane for lane in lanes if not lane.ended]
    if not going:
        return {"items": [], "more": False, "next_skip": lanes[0].next, "reading": None}
    first = going[0]
    return {
        "items": [],
        "more": True,
        "next_skip": first.next,
        "reading": {"genre": first.genre if len(going) == 1 else None, "step": first.step},
    }


def _page_tried(
    addon: dict[str, Any], kind: str, catalog_id: str, search: str | None, genre: str, skip: int
) -> dict[str, Any] | AddonError:
    """One page of one genre's list, asked a second time if the first fails: the page, or
    what went wrong the second time. (Anything but an add-on's failure is a fault here, and
    is raised as it is.)"""
    try:
        return catalog(addon, kind, catalog_id, search=search, genre=genre, skip=skip)
    except AddonError:
        time.sleep(ALSO_RETRY_S)
    try:
        return catalog(addon, kind, catalog_id, search=search, genre=genre, skip=skip)
    except AddonError as exc:
        return exc


SEARCH_PAGES = 3  # of one add-on's answer to a search, when it has pages
# An add-on whose search has taken this long is asked nothing more of it (2026-12-30): four slow
# answers one after another held every search up for half a minute. What it gave counts.
SEARCH_FOR_S = 8.0


def search(addons: list[dict[str, Any]], kind: str, query: str) -> dict[str, Any]:
    """Everything of one kind that these add-ons find for some words: `{items: [Item],
    problems: [{addon, message}], asked: [{addon_id, answered}]}` (the owner, 2026-10-13: a
    search "searches the whole database", whichever list is showing, and brings "all the Avengers").

    Until then a search asked only the list that was chosen, and only a list that takes
    a search had a search box at all. Here every add-on is asked, of the first of its
    lists of this kind that takes a search, in the owner's order, and what they find is
    put together, each title once.

    An add-on gives a search's best few and no more (the film-details one: sixteen,
    whatever `skip` says; checked that day). So each is asked a second time with "the"
    before the words, which brings titles the first answer had no room for; of those,
    only the ones with every word of the search in their name are kept, so nothing
    unlike what was asked for is added. An add-on that fails is named in `problems`
    and the rest still answer.

    The add-ons are asked at once (2026-12-23), each one's own pages in turn, and what they
    find is put together in the owner's order, never the order the answers came in."""
    words = " ".join(query.split())
    if not words:
        raise AddonError("Type something to search for first.")
    wanted = [word.casefold() for word in words.split()]
    items: list[dict[str, Any]] = []
    seen: set[str] = set()
    problems: list[dict[str, str]] = []

    def take(found: list[dict[str, Any]], *, only_alike: bool) -> int:
        new = 0
        for item in found:
            name = str(item.get("name") or "").casefold()
            if item["id"] in seen or (only_alike and not all(word in name for word in wanted)):
                continue
            seen.add(item["id"])
            items.append(item)
            new += 1
        return new

    wider = None if wanted[0] == "the" else f"the {words}"
    asked: list[tuple[dict[str, Any], str]] = []  # (add-on, its list that takes a search)
    for addon in addons:
        if not supports(addon, "catalog", kind):
            continue
        listing = next(
            (
                one
                for one in addon.get("catalogs") or []
                if one.get("type") == kind
                and any(extra["name"] == "search" for extra in one["extra"])
                and not any(
                    extra.get("required") and extra["name"] != "search" for extra in one["extra"]
                )
            ),
            None,
        )
        if listing is not None:
            asked.append((addon, listing["id"]))

    def ask(pair: tuple[dict[str, Any], str]) -> tuple[list[Any], list[Any], AddonError | None]:
        """One add-on's pages and its wider answer, and what went wrong, if it did, after
        whatever came before it."""
        addon, listing_id = pair
        pages: list[list[dict[str, Any]]] = []
        wide: list[dict[str, Any]] = []
        own: set[str] = set()
        began = time.monotonic()
        try:
            skip = 0
            for _ in range(SEARCH_PAGES):
                page = catalog(addon, kind, listing_id, search=words, skip=skip)
                pages.append(page["items"])
                fresh = {item["id"] for item in page["items"]} - own
                own |= fresh
                # An add-on that takes no notice of `skip` sends the same again: stop.
                if not fresh or not page["more"] or time.monotonic() - began >= SEARCH_FOR_S:
                    break
                skip = page["next_skip"]
            if wider is not None and time.monotonic() - began < SEARCH_FOR_S:
                wide = catalog(addon, kind, listing_id, search=wider)["items"]
        except AddonError as exc:
            return pages, wide, exc
        return pages, wide, None

    heard: list[tuple[dict[str, Any], AddonError | None]] = []
    for (addon, _), (pages, wide, failed) in zip(asked, _at_once(asked, ask), strict=True):
        heard.append((addon, None if pages else failed))  # a page of it is an answer
        for page in pages:
            take(page, only_alike=False)
        take(wide, only_alike=True)
        if failed is not None and not failed.has_none:  # (an HTTP 404 is one that found nothing)
            named_as = str(addon.get("name") or "An add-on")
            problems.append({"addon": named_as, "message": failed.message})
    return {"items": items, "problems": problems, "asked": _who_answered(heard)}


def _text(value: Any) -> str | None:
    return value if isinstance(value, str) and value.strip() else None


def _minutes(runtime: Any) -> int | None:
    """A length as add-ons write it, in minutes: "120 min", "2h 5min" (2026-12-29: that was taken
    for 2 minutes), "1 hour, 57 min", "2 hr", or a number alone."""
    said = str(runtime) if isinstance(runtime, int) and not isinstance(runtime, bool) else runtime
    if not isinstance(said, str):
        return None
    hours = re.match(
        r"\s*(\d{1,2})\s*h(?:(?:ou)?rs?)?(?![a-z-])\.?[\s,:]*(?:and\s*)?(\d{1,2}(?!\d))?",
        said,
        re.I | re.A,
    )
    if hours:
        return (int(hours.group(1)) * 60 + int(hours.group(2) or 0)) or None
    found = re.match(r"\s*(\d{1,4})(?!\d)", said, re.A)
    return int(found.group(1)) or None if found else None


def _year(meta: dict[str, Any]) -> str | None:
    for key in ("releaseInfo", "year"):
        said = meta.get(key)
        if isinstance(said, (str, int)) and not isinstance(said, bool) and str(said).strip():
            return str(said).strip()
    released = _text(meta.get("released"))
    return released[:4] if released else None


def _rating(value: Any) -> float | None:
    try:
        rating = float(value) if value not in (None, "", "N/A") else None
    except (TypeError, ValueError, OverflowError):
        return None
    # ("NaN" is a number to Python, and can't be written in an answer: the app couldn't read it.)
    return rating if rating is not None and math.isfinite(rating) else None


def _item(meta: Any, kind: str) -> dict[str, Any] | None:
    """One film or channel as a list shows it (docs/ENGINE_API.md → Item)."""
    if not isinstance(meta, dict) or not _text(meta.get("id")) or not _text(meta.get("name")):
        return None
    return {
        "id": meta["id"],
        "type": _text(meta.get("type")) or kind,
        "name": meta["name"],
        "poster": _text(meta.get("poster")),
        "poster_shape": _text(meta.get("posterShape")) or "poster",
        "year": _year(meta),
        "rating": _rating(meta.get("imdbRating")),
        "genres": _texts(meta.get("genres")) or _texts(meta.get("genre")),
    }


def _video(raw: Any) -> dict[str, Any] | None:
    """One of a channel's videos (or a series' episodes). A channel video's id ends in
    the video's own id, which is what plays it."""
    if not isinstance(raw, dict) or not _text(raw.get("id")):
        return None
    last = raw["id"].rsplit(":", 1)[-1]
    is_channel_video = raw["id"].startswith("yt_id:") and YOUTUBE_ID.fullmatch(last)
    return {
        "id": raw["id"],
        "title": _text(raw.get("title")) or _text(raw.get("name")) or "",
        "thumbnail": _text(raw.get("thumbnailHigh")) or _text(raw.get("thumbnail")),
        "released": _text(raw.get("released")) or _text(raw.get("publishedAt")),
        "season": a_whole_number(raw.get("season")),
        "episode": a_whole_number(raw.get("episode")),
        "overview": _text(raw.get("overview")) or _text(raw.get("description")),
        "video_id": last if is_channel_video else None,
    }


def _none_has(message: str) -> AddonError:
    none = AddonError(message)
    none.has_none = True
    return none


def meta(addon: dict[str, Any], kind: str, item_id: str) -> dict[str, Any]:
    """One film's or channel's details (docs/ENGINE_API.md → Details)."""
    if not supports(addon, "meta", kind, item_id):
        raise _none_has(f"{addon.get('name', 'That add-on')} has no details for that.")
    raw = _http(build_url(addon["base"], "meta", kind, item_id))
    found = raw.get("meta") if isinstance(raw, dict) else None
    item = _item(found, kind)
    if item is None or not isinstance(found, dict):
        raise _none_has(f"{addon.get('name', 'The add-on')} has no details for that.")
    trailers = [
        t["ytId"]
        for t in a_list(found.get("trailerStreams"))
        if isinstance(t, dict)
        and isinstance(t.get("ytId"), str)
        and YOUTUBE_ID.fullmatch(t["ytId"])
    ]
    videos = [v for v in (_video(raw) for raw in a_list(found.get("videos"))) if v is not None]
    # Newest first: a channel's videos come oldest first.
    videos.sort(key=lambda v: v["released"] or "", reverse=True)
    return {
        **item,
        "description": _text(found.get("description")),
        "background": _text(found.get("background")),
        "logo": _text(found.get("logo")),
        "runtime_min": _minutes(found.get("runtime")),
        "cast": _texts(found.get("cast")),
        "directors": _texts(found.get("director")),
        "trailer_video_id": trailers[0] if trailers else None,
        "videos": videos,
    }


# ---- streams -----------------------------------------------------------------------------

QUALITY = re.compile(r"\b(4k|2160p|1440p|1080p|720p|480p|360p)\b", re.I)
CAM = re.compile(r"\b(cam|camrip|hdcam|telesync|ts|hdts|telecine|tc)\b", re.I)


def quality_of(*texts: str | None) -> str | None:
    """What a stream says its picture is, from its name: "cam" for one filmed off a
    screen (it says so before any size), or else the size ("1080p", "4k")."""
    words = " ".join(t for t in texts if t)
    if CAM.search(words):
        return "cam"
    found = QUALITY.search(words)
    if found is None:
        return None
    size = found.group(1).lower()
    return "4k" if size == "2160p" else size


SIZE = re.compile(r"(?<![\w.,])(\d+(?:[.,]\d+)?)\s*([KMGT])i?B\b", re.I)
# An add-on's "MB" is 1,048,576 bytes: the public-domain add-on's "859.37 MB" is a file
# of 901 million bytes.
SIZE_UNIT = {"k": 1024, "m": 1024**2, "g": 1024**3, "t": 1024**4}
MAX_SIZE = 1024**5  # more than this isn't a film's size


def size_of(hints: object, *texts: str | None) -> int | None:
    """How big a stream says its file is, in bytes, or None if it doesn't say. The
    add-on's own figure comes first (`behaviorHints.videoSize`, the protocol's field for
    it); else the size written in its name or title ("💾 859.37 MB", "1,4 GB")."""
    given = hints.get("videoSize") if isinstance(hints, dict) else None
    if isinstance(given, int) and not isinstance(given, bool) and 0 < given <= MAX_SIZE:
        return given
    found = SIZE.search(" ".join(t for t in texts if t))
    if found is None:
        return None
    size = round(float(found.group(1).replace(",", ".")) * SIZE_UNIT[found.group(2).lower()])
    return size if 0 < size <= MAX_SIZE else None


def _stream(raw: Any) -> dict[str, Any] | None:
    """One way to play something (docs/ENGINE_API.md → Stream). Which field it has says
    what kind it is; one with none the engine knows is left out."""
    if not isinstance(raw, dict):
        return None
    name, title = _text(raw.get("name")), _text(raw.get("title")) or _text(raw.get("description"))
    stream: dict[str, Any] = {
        "name": name,
        "title": title,
        "quality": quality_of(name, title),
        "size": size_of(raw.get("behaviorHints"), name, title),
        "url": None,
        "video_id": None,
        "info_hash": None,
        "file_index": None,
        "trackers": [],
    }
    hints = raw.get("behaviorHints") if isinstance(raw.get("behaviorHints"), dict) else {}
    url = _text(raw.get("url"))
    if url and split_url(url).scheme in ("http", "https"):
        # One that needs its own headers, or isn't a plain web video, can't be handed
        # to the player as it is.
        plain = not hints.get("notWebReady") and not hints.get("proxyHeaders")
        return {**stream, "kind": "url" if plain else "url_special", "url": url}
    if isinstance(raw.get("ytId"), str) and YOUTUBE_ID.fullmatch(raw["ytId"]):
        return {**stream, "kind": "youtube", "video_id": raw["ytId"]}
    if isinstance(raw.get("infoHash"), str) and INFO_HASH.fullmatch(raw["infoHash"]):
        trackers = [
            source[len("tracker:") :]
            for source in _texts(raw.get("sources"))
            if source.startswith("tracker:")
        ]
        index = raw.get("fileIdx")
        return {
            **stream,
            "kind": "torrent",
            "info_hash": raw["infoHash"].lower(),
            "file_index": a_whole_number(index),
            "trackers": trackers,
        }
    return None


def streams(
    addons: list[dict[str, Any]],
    kind: str,
    item_id: str,
    heard: Callable[[dict[str, Any]], None] | None = None,
) -> dict[str, Any]:
    """Every way to play one film, from every add-on that offers streams for it:
    `{sources: [{addon_id, addon, streams: [Stream]}], problems: [{addon, message}],
    asked: [{addon_id, answered}]}`.
    An add-on that fails is named in `problems` and the rest still answer (one that answers that
    it has none, an HTTP 404 or 410, hasn't failed). They're asked at
    once (2026-12-23: in turn, the wait was every add-on's time added up, eight seconds more
    for each one that was down), and answer in the owner's order, never the order they came
    in, which the next episode's rule and the three of a quality go by.

    `heard` (2026-12-24) is given each add-on's part of that as it comes, from the thread that
    asked it: `{place, of, source, problem}`, its place among the ones asked, from 0, how many
    those are, and what `sources` or `problems` will have of it (both None: it has nothing)."""
    asked = [addon for addon in addons if supports(addon, "stream", kind, item_id)]
    parts: list[dict[str, Any]] = [{} for _ in asked]

    def came(place: int, raw: Any) -> None:
        addon, source, problem = asked[place], None, None
        if isinstance(raw, AddonError):
            # One that answered that it has none has nothing to say, and isn't one that couldn't be
            # asked (2026-12-28: the page said its "error", and offered to ask it again for ever).
            if not raw.has_none:
                problem = {"addon": addon["name"], "message": raw.message}
        else:
            given = raw.get("streams") if isinstance(raw, dict) else None
            given = given if isinstance(given, list) else []
            found = [s for s in (_stream(one) for one in given) if s is not None]
            if found:
                source = {"addon_id": addon["id"], "addon": addon["name"], "streams": found}
        parts[place] = {"source": source, "problem": problem}
        if heard is not None:
            heard({"place": place, "of": len(asked), **parts[place]})

    answers = _at_once(asked, lambda a: _http(build_url(a["base"], "stream", kind, item_id)), came)
    failed = [one if isinstance(one, AddonError) else None for one in answers]
    return {
        "sources": [part["source"] for part in parts if part["source"] is not None],
        "problems": [part["problem"] for part in parts if part["problem"] is not None],
        "asked": _who_answered(zip(asked, failed, strict=True)),
    }


# ---- subtitles (2026-12-24) --------------------------------------------------------------
#
# The owner, "All ten", to: "All: subtitles from your plugins when a film has none. Your plugins
# would be told which film it is." The app asks once for a film that's open and has none in the
# owner's language, never for one from an add-on for adults only (`kept_to`), and hands the text
# of the one chosen to its player from memory: nothing is written.
#
# The protocol: `{base}/subtitles/{type}/{id}.json` → `{subtitles: [{id, url, lang}]}`, `lang` an
# ISO 639 code (most send "eng") or any words. It also has room for the film's file: its name,
# its size and a hash of it, after the id. **None of them is ever sent**: an add-on is told which
# film or episode it is, as when it's asked for ways to play, and nothing more.

SUBTITLES_AT_MOST = 3
SUBTITLES_LOOKED_AT = 2000  # of one add-on's answer: one of every language is some hundreds
SUBTITLE_BYTES = 5 * 1024 * 1024
SUBTITLE_TIMEOUT_S = 8.0  # for the whole file, whatever arrives of it meanwhile
SUBTITLE_HOPS = 4


def subtitles_for(
    addons: list[dict[str, Any]], kind: str, item_id: str, languages: list[str]
) -> dict[str, Any]:
    """Subtitles for one film or episode in one language, given by every code and name it goes
    by: `{subtitles: [{addon_id, addon, url}], problems}`. At most `SUBTITLES_AT_MOST`: the first
    of each add-on in the owner's order, then the second of each. Nothing of an add-on's own
    words about them is passed on."""
    asked = [addon for addon in addons if supports(addon, "subtitles", kind, item_id)]
    answers = _at_once(
        asked, lambda addon: _http(build_url(addon["base"], "subtitles", kind, item_id))
    )
    wanted = {one.strip().lower() for one in languages if one.strip()}
    problems, each = [], []
    for addon, raw in zip(asked, answers, strict=True):
        if isinstance(raw, AddonError):
            problems.append({"addon": addon["name"], "message": raw.message})
            continue
        given = raw.get("subtitles") if isinstance(raw, dict) else None
        found: list[str] = []
        for one in given[:SUBTITLES_LOOKED_AT] if isinstance(given, list) else []:
            if not isinstance(one, dict) or not _in_language(one.get("lang"), wanted):
                continue
            url = one.get("url")
            if isinstance(url, str) and url not in found and _may_ask(url, addon):
                found.append(url)
        each.append([{"addon_id": addon["id"], "addon": addon["name"], "url": u} for u in found])
    in_turn = [one[place] for place in range(SUBTITLES_AT_MOST) for one in each if place < len(one)]
    return {"subtitles": in_turn[:SUBTITLES_AT_MOST], "problems": problems}


def subtitle_text(addon: dict[str, Any], url: str, languages: list[str]) -> dict[str, str]:
    """One of those files, as text the film player reads: `{text, form}` (`subtitles.read`)."""
    raw = _http_file(url, addon)
    text, form = subtitles.read(raw, [one.strip().lower() for one in languages])
    return {"text": text, "form": form}


def _in_language(lang: Any, wanted: set[str]) -> bool:
    """ "eng", "en", "en-US" and "English" are all English."""
    if not isinstance(lang, str):
        return False
    said = lang.strip().lower()
    return said in wanted or re.split(r"[-_ (]", said, maxsplit=1)[0] in wanted


def _may_ask(url: str, addon: dict[str, Any]) -> bool:
    """Whether a file an add-on names may be fetched: from the web, and from this computer or
    the home network only when that's where the add-on itself is. (An answer that names the
    router, or something running on this Mac, would have the engine ask it.)"""
    try:
        parts, own = urlsplit(url), urlsplit(addon["base"])
        parts.port  # noqa: B018 - raises for one that isn't a port
    except ValueError:
        return False
    if parts.scheme not in ("http", "https") or not parts.hostname:
        return False
    return parts.hostname == own.hostname or not _is_near(parts.hostname)


def _leads_near(url: str, addon: dict[str, Any]) -> bool:
    """Whether a file's address (`_may_ask` said it may be asked) is one that's looked up to
    this computer or the home network, or can't be looked up (2026-12-25: a name on the
    internet can be given any address, the router's too)."""
    host = split_url(url).hostname or ""
    if host == urlsplit(addon["base"]).hostname:
        return False
    try:
        found = {str(one[4][0]) for one in socket.getaddrinfo(host, None)}
    except (OSError, UnicodeError):
        return True
    return not found or any(_is_near(address) for address in found)


def _is_near(host: str) -> bool:
    host = host.rstrip(".")
    if host == "localhost" or host.endswith((".localhost", ".local")):
        return True
    if "." not in host and ":" not in host:
        return True  # a name (or an address as one number) only this network knows
    try:
        return not ipaddress.ip_address(host).is_global
    except ValueError:  # a name; or an address in a form only an old program reads ("0x7f.1")
        return re.fullmatch(r"0x[0-9a-f]*|\d+", host.rsplit(".", 1)[-1]) is not None


def _http_file(url: str, addon: dict[str, Any]) -> bytes:
    """A subtitles file, `SUBTITLE_BYTES` at most and in `SUBTITLE_TIMEOUT_S`, however slowly
    it comes (2026-12-25: a server that sent it a little at a time was waited on for over half
    a minute): it's fetched on a thread of its own, and no longer waited for after that."""
    if os.environ.get(REPLAY_ENV):
        raise ReplayMissError(
            "Replay mode: add-ons are never reached. Stand in for addons._http_file."
        )
    costs.count(costs.QUESTIONS)
    late = time.monotonic() + SUBTITLE_TIMEOUT_S
    got: list[bytes | Exception] = []

    def fetch() -> None:
        try:
            got.append(_file_at(url, addon, late))
        except Exception as exc:  # raised below, for whoever asked
            got.append(exc)

    thread = threading.Thread(target=fetch, name="subtitles", daemon=True)
    thread.start()
    thread.join(SUBTITLE_TIMEOUT_S)
    if not got:
        raise AddonError("Those subtitles took too long to arrive.")
    if isinstance(got[0], Exception):
        raise got[0]
    return got[0]


def _file_at(url: str, addon: dict[str, Any], late: float) -> bytes:
    """What's at `url`, before `late`. Where it's sent on to is checked as the address itself
    was."""
    import requests
    import urllib3

    try:
        for _ in range(SUBTITLE_HOPS):
            if not _may_ask(url, addon) or _leads_near(url, addon):
                break
            with _session().get(
                url, timeout=SUBTITLE_TIMEOUT_S / 2, headers={"User-Agent": USER_AGENT},
                stream=True, allow_redirects=False,
            ) as response:  # fmt: skip
                if response.is_redirect:
                    url = urljoin(url, response.headers["location"])
                    continue
                if response.status_code != 200:
                    break
                got = bytearray()
                # What has come, however little (`iter_content` waits for all of its 64 KB).
                while piece := response.raw.read1(64 * 1024, decode_content=True):
                    got += piece
                    if len(got) > SUBTITLE_BYTES:
                        raise AddonError("Those subtitles are too big: 5 MB is the most.")
                    if time.monotonic() > late:
                        raise AddonError("Those subtitles took too long to arrive.")
                return bytes(got)
    except (requests.exceptions.Timeout, urllib3.exceptions.TimeoutError):
        raise AddonError("Those subtitles took too long to arrive.") from None
    except (requests.exceptions.RequestException, urllib3.exceptions.HTTPError, ValueError):
        pass
    raise AddonError("Those subtitles couldn't be fetched.")


# ---- the owner's list of add-ons ---------------------------------------------------------


def listed(*, again: bool = False) -> list[dict[str, Any]]:
    """The owner's add-ons, in their order. The first time, the app's own few are
    fetched and kept; one of those that can't be reached is left out for now, and tried
    again a few minutes later (`_with_new_ones`), or at once with `again` (Try Again)."""
    if again:
        _starting_missed.clear()
        ask_in_full()
    return _shown(_everything())


def unread() -> list[str]:
    """What the app's own add-ons that couldn't be read yet have lists of ("anime"), those that
    have never been in the owner's list (2026-12-28: a page said none of them had a kind of list,
    when the one that does hadn't been read)."""
    from musicorg import config

    offered: Iterable[str] | None = config.addons_offered()
    if offered is None:
        offered = () if config.load_addons() is None else FIRST_STARTING
    return sorted({
        kind for address in STARTING if address not in offered
        for kind in STARTING_KINDS.get(address, ())
    })  # fmt: skip


_for_child = False


def set_for_child(on: bool) -> None:
    """This engine is running for a child's profile (or isn't any more): there, an
    add-on for adults only isn't in the list at all, so nothing can be asked of it."""
    global _for_child
    _for_child = on


def for_child() -> bool:
    return _for_child


def is_adult(addon: dict[str, Any]) -> bool:
    return addon.get("adult") is True


def _shown(addons: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [one for one in addons if not is_adult(one)] if _for_child else addons


def _everything() -> list[dict[str, Any]]:
    """The whole kept list, adults-only add-ons included: what a change is made to, so
    that one made in a child's profile never drops what that profile can't see."""
    from musicorg import config

    saved = config.load_addons()
    if saved is not None:
        return _with_new_ones(saved)
    # Those that answered are kept (2026-12-24: with one of them down nothing was, and every
    # list, search and title's page read all of them again first). None did: the computer is
    # offline, most likely, and they're asked again next time.
    found = _starting(STARTING)
    return _put_in(found, offered=list(found)) if found else []


# When each of the app's own add-ons couldn't be read, by the list it was for.
_starting_missed: dict[tuple[str, str], float] = {}


def _starting(addresses: Iterable[str]) -> dict[str, dict[str, Any]]:
    """These of the app's own add-ons, read at once: the ones that answered, by address."""
    from musicorg import config

    asked, kept_in = list(addresses), str(config.addons_path())
    # Missed from the moment it's asked: nothing else that needs the list meanwhile (a plugin
    # taken out, a page) asks it too, and waits for it (2026-12-28).
    for address in asked:
        _starting_missed[(kept_in, address)] = time.monotonic()
    found = {}
    for address, answer in zip(asked, _at_once(asked, load), strict=True):
        if isinstance(answer, AddonError):
            log.warning("A starting add-on couldn't be read: %s", answer.message)
            _starting_missed[(kept_in, address)] = time.monotonic()
        else:
            _starting_missed.pop((kept_in, address), None)
            found[address] = answer
    return found


def _put_in(fresh: dict[str, dict[str, Any]], *, offered: Iterable[str]) -> list[dict[str, Any]]:
    """Put these add-ons, just read, by address, at the end of the owner's list **as it is
    now** (2026-12-24: reading them can take seconds, and what the owner removed or moved
    meanwhile came back), and keep it. `offered`: the app's own that it has been given."""
    from musicorg import config

    current = config.load_addons() or []
    have = {base_of(one["address"]) for one in current if isinstance(one.get("address"), str)}
    current += [one for address, one in fresh.items() if base_of(address) not in have]
    given = config.addons_offered() or []
    config.save_addons(current, offered=list(dict.fromkeys([*given, *offered])))
    return current


def _with_new_ones(saved: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """The owner's kept list, with any starting add-on this version brings that their
    list has never been given put at the end, once. One they removed stays removed; one
    that can't be reached now is tried again, every few minutes at most."""
    from musicorg import config

    offered = config.addons_offered()
    if offered is None:
        offered = list(FIRST_STARTING)
    new = [address for address in STARTING if address not in offered]
    have = {base_of(one["address"]) for one in saved if isinstance(one.get("address"), str)}
    there = [address for address in new if base_of(address) in have]
    now, kept_in = time.monotonic(), str(config.addons_path())
    due = [
        address for address in new
        if address not in there
        and now - _starting_missed.get((kept_in, address), -math.inf) >= STARTING_AGAIN_S
    ]  # fmt: skip
    if not there and not due:
        return saved
    found = _starting(due)
    if not there and not found:
        # Reading them took seconds: the list as it is now, not as it was before.
        now_kept = config.load_addons()
        return saved if now_kept is None else now_kept
    return _put_in(found, offered=[*offered, *there, *found])


def add(text: str) -> list[dict[str, Any]]:
    """Add the add-on at this address to the owner's list (or read it afresh if that
    address is there already), and give the list.

    **An add-on is told from another by its address, not by the id it gives itself**
    (the owner, 2026-10-11). Some add-ons keep their settings in the address, so one
    add-on set up two ways is two addresses with one id and one name: both are kept,
    each asked at its own address. Until then the second took the first's place."""
    from musicorg import config

    ask_in_full()  # the owner's click, as Try Again is
    address = manifest_address(text)
    raw = _http(address)
    fresh = read_manifest(address, raw)
    never = config.load_addons() is None
    if _for_child and is_adult(fresh):
        raise AddonError("That add-on is for adults only, and this is a child's profile.")
    current = _everything()
    there = next((one for one in current if _place(one["base"]) == _place(fresh["base"])), None)
    others = [one for one in current if one is not there]
    if there is None and _to_be_set_up(raw, address):
        raise AddonError(
            f"{fresh['name']} has to be set up on its own page first. Open "
            f"{fresh['base']}/configure in a browser, then paste the address it gives you here."
        )
    # Read afresh, an add-on keeps its place in the list, the id the list knows it by,
    # and the owner's word on whether it's for adults only.
    if there is not None:
        fresh = _by_the_owners_word(fresh, there)
    fresh = _told_apart(fresh, others, known_as=there["id"] if there else None)
    if there is not None:
        current = [fresh if one is there else one for one in current]
    else:
        current.append(fresh)
    # Added before any of the app's own could be read: none of those has been given yet
    # (2026-12-28: a list with nothing said of them is one from before that was written down, so
    # the first three were taken as given, and never came).
    none_given = never and config.addons_offered() is None
    config.save_addons(current, offered=[] if none_given else None)
    return _shown(current)


def _to_be_set_up(raw: Any, address: str) -> bool:
    """Whether an add-on says it does nothing until it's set up (the format's own word,
    `behaviorHints.configurationRequired`), at an address with nothing set up in it: until
    2026-12-30 it was added as if it were ready, and nothing ever said why it had nothing to
    play. What's set up goes in the address, so one with anything more in it is taken at the
    owner's word."""
    hints = raw.get("behaviorHints") if isinstance(raw, dict) else None
    needs = isinstance(hints, dict) and hints.get("configurationRequired") is True
    url = split_url(address)
    return needs and url.path == MANIFEST and not url.query


def _by_the_owners_word(fresh: dict[str, Any], there: dict[str, Any]) -> dict[str, Any]:
    """An add-on read afresh, with what the owner said of the one that's in the list (`mark_adult`):
    for adults only though it doesn't say so, or not though it does. Only the first was kept until
    2026-12-30, so "Not Adults Only" would have gone at the next reading, once a week."""
    says_not = there.get("not_adult") is True
    kept = {**fresh, "adult": (is_adult(fresh) and not says_not) or is_adult(there)}
    return {**kept, "not_adult": True} if says_not else kept


def read_again() -> tuple[list[dict[str, Any]], int]:
    """Each add-on in the owner's list read afresh from its address, and how many answered: once a
    week, as the app asks (2026-12-30, the video apps' rule). What an add-on has was read when it
    was added and never again, so a list by year stayed on the year it was added in, and a list its
    maker added or took away was missed.

    One that doesn't answer stays as it was. Each keeps its place, the id the list knows it by and
    the owner's word on whether it's for adults only, and the list is the one there is once they've
    been read: what the owner took out or moved meanwhile stays so."""
    from musicorg import config

    kept = config.load_addons()
    if not kept:
        return listed(), 0
    asked = [one["address"] for one in kept if isinstance(one.get("address"), str)]
    fresh = {
        address: answer for address, answer in zip(asked, _at_once(asked, load), strict=True)
        if not isinstance(answer, AddonError)
    }  # fmt: skip
    before = config.load_addons() or []
    current = list(before)
    for place, one in enumerate(before):
        answer = fresh.get(one.get("address"))
        if answer is None:
            continue
        answer = _by_the_owners_word(answer, one)
        others = current[:place] + current[place + 1 :]
        current[place] = _told_apart(answer, others, known_as=one["id"])
    if current != before:
        config.save_addons(current)
    return _shown(current), len(fresh)


def _place(base: str) -> str:
    """Where an add-on is, for telling whether two addresses are the same one: capitals
    in the scheme and the host's name don't count; everything after does (settings
    kept in the path are what makes two of one add-on different)."""
    url = urlsplit(base)
    return f"{url.scheme.lower()}://{url.netloc.lower()}{url.path}"


def _told_apart(
    fresh: dict[str, Any], others: list[dict[str, Any]], *, known_as: str | None
) -> dict[str, Any]:
    """An add-on going into the list, with an id and a name no other there has.

    - Its id is the one it was known by (`known_as`: it's being read afresh), else the
      id its manifest gives. If another address has that id, its own is made from the
      manifest's id and its address ("org.example@3fa1c2d4"): the same each time it's
      added, so nothing kept under it is lost.
    - Its name is the manifest's, with " (2)", " (3)" after it if another add-on in the
      list is called that: the film's page says which add-on a way to play is from.
    """
    ids = {one["id"] for one in others}
    names = {one["name"] for one in others}
    its_id = known_as or fresh["id"]
    if its_id in ids:
        mark = hashlib.sha1(_place(fresh["base"]).encode(), usedforsecurity=False).hexdigest()
        its_id = f"{fresh['id']}@{mark[:8]}"
    name, number = fresh["name"], 2
    while name in names:
        name, number = f"{fresh['name']} ({number})", number + 1
    return {**fresh, "id": its_id, "name": name}


def mark_adult(addon_id: str, on: bool) -> list[dict[str, Any]]:
    """The owner says an add-on is for adults only (or isn't): one that doesn't say so
    itself. Not in a child's profile, where the mark can't be taken off."""
    from musicorg import config

    if _for_child:
        raise AddonError("That can't be changed in a child's profile.")
    current = _everything()
    if not any(one["id"] == addon_id for one in current):
        raise AddonError("That add-on isn't in your list any more.")
    # That it isn't is written down beside it, for when it's read again (`_by_the_owners_word`).
    current = [
        {**one, "adult": on, "not_adult": not on} if one["id"] == addon_id else one
        for one in current
    ]
    config.save_addons(current)
    return current


def remove(addon_id: str) -> list[dict[str, Any]]:
    from musicorg import config

    if not any(one["id"] == addon_id for one in listed()):
        return listed()  # not there (or not this profile's to see): nothing changes
    current = [one for one in _everything() if one["id"] != addon_id]
    config.save_addons(current)
    return _shown(current)


def reorder(addon_ids: list[str]) -> list[dict[str, Any]]:
    """Put the owner's add-ons in this order (the first one that has a film's details
    is the one asked for them). The ids must be exactly the ones in the list."""
    from musicorg import config

    current = {one["id"]: one for one in listed()}
    if sorted(addon_ids) != sorted(current):
        raise AddonError("The list of add-ons has changed. Look at it again and try once more.")
    ordered = [current[addon_id] for addon_id in addon_ids]
    # The ones this profile can't see keep their places after the rest.
    unseen = [one for one in _everything() if one["id"] not in current]
    config.save_addons(ordered + unseen)
    return ordered


def restore() -> list[dict[str, Any]]:
    """Put back whichever of the app's own starting add-ons isn't in the owner's list,
    after the ones that are. One that can't be reached says so."""
    ask_in_full()
    current = _everything()
    have = {base_of(one["address"]) for one in current}
    missing = [address for address in STARTING if base_of(manifest_address(address)) not in have]
    if not missing:
        return _shown(current)
    return _shown(_put_in({address: load(address) for address in missing}, offered=missing))


def named(addon_id: str) -> dict[str, Any]:
    for addon in listed():
        if addon["id"] == addon_id:
            return addon
    raise AddonError("That add-on isn't in your list any more.")


def kept_to(adult: bool) -> list[dict[str, Any]]:
    """The add-ons on one side of the fence: the ones for adults only, or all the
    others. A page asks one side or the other, never both: an ordinary film's page is
    never answered by an add-on for adults, and the other way about."""
    return [addon for addon in listed() if is_adult(addon) == adult]


def details(
    kind: str,
    item_id: str,
    addon_id: str | None = None,
    *,
    adult: bool = False,
    gone: Collection[str] = (),
) -> dict[str, Any]:
    """One film's or channel's details, from the add-on named or else the first in the
    list that has details for it. Only from the side of the fence asked (`kept_to`).
    A series' episodes are from the first that lists any (2026-12-28: one that had its name
    alone hid them); with none listed, `episodes_unasked` says whether one couldn't be asked.
    The error `has_none` only when every one that could be asked answered that it has none
    (2026-12-28, as the video apps): one that didn't answer raises its own trouble, but for
    one in `gone`, which hasn't answered for a week: it's asked, and not waited on for that."""
    if addon_id is not None:
        addon = named(addon_id)
        if is_adult(addon) != adult:
            raise AddonError("That add-on isn't one this page asks.")
        return meta(addon, kind, item_id)
    problem: AddonError | None = None
    first: dict[str, Any] | None = None  # a series' details, with no episode listed
    for addon in kept_to(adult):
        if not supports(addon, "meta", kind, item_id):
            continue
        try:
            found = meta(addon, kind, item_id)
        except AddonError as exc:
            if not exc.has_none and addon.get("id") not in gone:
                problem = exc
            continue
        if kind != "series" or found["videos"]:
            return {**(first or found), "videos": found["videos"]}
        first = first or found
    if first is not None:
        return {**first, "episodes_unasked": problem is not None}
    raise problem or _none_has("None of your add-ons has details for that.")
