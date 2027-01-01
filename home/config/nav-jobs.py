"""Brings jobs.json, the active software ads in Oslo and Akershus, up to date with NAV's job vacancy feed.

The feed (https://navikt.github.io/pam-stilling-feed/) has no filters: it is every change to every ad in Norway. So this
reads the changes since the last run, drops the ads that went inactive or left the area, and fetches the full ad for
each active one in it, to decide whether it's a software job. jobs.json is also where it finds how far it got.

It leaves out contact details, as NAV's terms require for ads that have gone inactive.
"""

import json
import os
import re
import sys
import urllib.error
import urllib.request
from datetime import UTC, datetime, timedelta
from email.utils import format_datetime
from pathlib import Path

BASE = "https://pam-stilling-feed.nav.no"
# How far back to read when jobs.json doesn't say. To read that far again, after changing what's below, take out its
# `readTo`.
FIRST_RUN = timedelta(days=14)
# Oslo, then Akershus's 21 municipalities.
MUNICIPALITIES = {
    "OSLO",
    "ASKER", "AURSKOG-HØLAND", "BÆRUM", "EIDSVOLL", "ENEBAKK", "FROGN", "GJERDRUM", "HURDAL", "JEVNAKER", "LILLESTRØM",
    "LUNNER", "LØRENSKOG", "NANNESTAD", "NES", "NESODDEN", "NITTEDAL", "NORDRE FOLLO", "RÆLINGEN", "ULLENSAKER",
    "VESTBY", "ÅS",
}  # fmt: skip
KEYWORDS = re.compile(
    "utvikler|developer|engineer|ingeniør|programmer|backend|software|java|kotlin|python|golang|typescript"
    "|plattform|platform|devops",
    re.IGNORECASE,
)


def get(url, headers):
    request = urllib.request.Request(url if url.startswith("http") else BASE + url, headers=headers)
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read().decode(), response.headers


def changes(headers, read_to):
    """The newest entry of each ad changed since `read_to`, and where the next run has to start."""
    changed = {}
    page = "/api/v1/feed"
    while page:
        try:
            body, answer = get(page, {**headers, "If-Modified-Since": read_to})
        except urllib.error.HTTPError as error:
            if error.code == 304:  # Nothing new.
                break
            raise
        feed = json.loads(body)
        for item in feed.get("items") or []:
            changed[item["_feed_entry"]["uuid"]] = item
        read_to = answer.get("Last-Modified") or read_to
        page = feed.get("next_url")
    return changed, read_to


def in_area(entry):
    # Without the county that can follow a name, as in "Nes (Akershus)".
    municipality = re.sub(r" *\(.*", "", (entry.get("municipal") or "").upper())
    return entry.get("status") == "ACTIVE" and municipality in MUNICIPALITIES


def is_software(ad):
    return any(category.get("level1") == "IT" for category in ad.get("occupationCategories") or []) or bool(
        KEYWORDS.search(f"{ad.get('title')} {ad.get('jobtitle') or ''}")
    )


def summary(uuid, entry, ad, first_seen):
    places = (place.get("city") or place.get("municipal") for place in ad.get("workLocations") or [])
    categories = ((c.get("level1"), c.get("level2")) for c in ad.get("occupationCategories") or [])
    return {
        "uuid": uuid,
        "title": ad.get("title"),
        "employer": (ad.get("employer") or {}).get("name") or entry.get("businessName"),
        "location": ", ".join(filter(None, places)),
        "occupations": [" / ".join(filter(None, levels)) for levels in categories],
        "published": ad.get("published"),
        "applicationDue": ad.get("applicationDue"),
        "expires": ad.get("expires"),
        "link": f"https://arbeidsplassen.nav.no/stillinger/stilling/{uuid}",
        "applicationUrl": ad.get("applicationUrl"),
        "firstSeen": first_seen,
    }


def main(path):
    now = datetime.now(UTC)
    old = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    ads = {ad["uuid"]: ad for ad in old.get("ads", [])}

    # NAV's public token, which it replaces now and then.
    token = re.search(r"eyJ[\w-]+\.[\w-]+\.[\w-]+", get("/api/publicToken", {})[0])
    if not token:
        sys.exit("No token in the response of /api/publicToken")
    headers = {"Accept": "application/json", "Authorization": f"Bearer {token[0]}"}

    changed, read_to = changes(headers, old.get("readTo") or format_datetime(now - FIRST_RUN, usegmt=True))
    for uuid, item in changed.items():
        known = ads.pop(uuid, None)
        entry = item["_feed_entry"]
        if not in_area(entry):
            continue
        detail = json.loads(get(item["url"], headers)[0])
        ad = detail.get("ad_content") or detail.get("json") or detail
        if is_software(ad):
            first_seen = known["firstSeen"] if known else now.date().isoformat()
            ads[uuid] = summary(uuid, entry, ad, first_seen)

    active = [ad for ad in ads.values() if not ad.get("expires") or ad["expires"] >= now.isoformat()]
    active.sort(key=lambda ad: (ad["firstSeen"], ad.get("published") or ""), reverse=True)

    # Written beside it and then moved, so no one ever reads half a file.
    new = path.with_suffix(".new")
    result = {"updated": now.isoformat(timespec="seconds"), "readTo": read_to, "count": len(active), "ads": active}
    new.write_text(json.dumps(result, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(new, path)
    print(f"{len(changed)} changed ads in the feed, {len(active)} software ads in the list")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
