"""Writes jobs.json: what changed in the last two days among the software ads in Oslo and Akershus in NAV's feed.

The feed (https://navikt.github.io/pam-stilling-feed/) has no filters: it is every change to every ad in Norway. So this
reads the last two days of it, and fetches the full ad for each open one in the area, to decide whether it's a software
job. jobs.json has those in `ads`, new and edited alike, and in `closed` the links of the ads that closed. Those are of
every kind of job, as NAV removes the title and more from an ad that's stopped.

Each run replaces the file, so an ad that's no longer in it has only not changed lately. Two days and not one, so that
nothing is lost when a run, or a reader, misses a day.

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
LINK = "https://arbeidsplassen.nav.no/stillinger/stilling/"
LOOK_BACK = timedelta(days=2)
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


def changes(headers, since):
    """The newest entry of each ad changed since then."""
    changed = {}
    read_to = format_datetime(since, usegmt=True)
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
    return changed


def in_area(entry):
    # Without the county that can follow a name, as in "Nes (Akershus)".
    municipality = re.sub(r" *\(.*", "", (entry.get("municipal") or "").upper())
    return municipality in MUNICIPALITIES


def is_software(ad):
    return any(category.get("level1") == "IT" for category in ad.get("occupationCategories") or []) or bool(
        KEYWORDS.search(f"{ad.get('title')} {ad.get('jobtitle') or ''}")
    )


def summary(uuid, entry, ad):
    places = (place.get("city") or place.get("municipal") for place in ad.get("workLocations") or [])
    categories = ((c.get("level1"), c.get("level2")) for c in ad.get("occupationCategories") or [])
    return {
        "title": ad.get("title"),
        "employer": (ad.get("employer") or {}).get("name") or entry.get("businessName"),
        "location": ", ".join(filter(None, places)),
        "occupations": [" / ".join(filter(None, levels)) for levels in categories],
        "published": ad.get("published"),
        "applicationDue": ad.get("applicationDue"),
        "expires": ad.get("expires"),
        "link": LINK + uuid,
        "applicationUrl": ad.get("applicationUrl"),
    }


def main(path):
    now = datetime.now(UTC)
    since = now - LOOK_BACK

    # NAV's public token, which it replaces now and then.
    token = re.search(r"eyJ[\w-]+\.[\w-]+\.[\w-]+", get("/api/publicToken", {})[0])
    if not token:
        sys.exit("No token in the response of /api/publicToken")
    headers = {"Accept": "application/json", "Authorization": f"Bearer {token[0]}"}

    changed = changes(headers, since)
    ads, closed = [], []
    for uuid, item in changed.items():
        entry = item["_feed_entry"]
        if not in_area(entry):
            continue
        if entry.get("status") != "ACTIVE":
            closed.append(LINK + uuid)
            continue
        detail = json.loads(get(item["url"], headers)[0])
        ad = detail.get("ad_content") or detail.get("json") or detail
        if is_software(ad):
            ads.append(summary(uuid, entry, ad))
    ads.sort(key=lambda ad: ad["published"] or "", reverse=True)

    # Written beside it and then moved, so no one ever reads half a file.
    new = path.with_suffix(".new")
    result = {
        "updated": now.isoformat(timespec="seconds"),
        "changedSince": since.isoformat(timespec="seconds"),
        "ads": ads,
        "closed": closed,
    }
    new.write_text(json.dumps(result, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(new, path)
    print(
        f"{len(changed)} changed ads in the feed: {len(ads)} open software ads and {len(closed)} closed ads in the area"
    )


if __name__ == "__main__":
    main(Path(sys.argv[1]))
