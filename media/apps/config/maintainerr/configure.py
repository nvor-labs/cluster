"""Applies maintainerr/rules.json to Maintainerr through its API, so its connections, schedules and rules live in git.
It also gives Sonarr and Radarr their Jellyfin connection, so Jellyfin drops a file from its library as soon as they
delete it (Maintainerr deletes through them), instead of at its next scheduled library scan.

Runs once at every deploy, in the maintainerr-config container, after Maintainerr is healthy. Safe to run again: it only
saves a connection when it differs, and updates a rule group in place when one with the same name already exists.
Rule groups that are in Maintainerr but not in rules.json are left alone.

Ids in rules.json, from Maintainerr's source (packages/contracts/src/rules/constants.ts and
apps/server/src/modules/rules/constants/rules.constants.ts):
- firstVal [6, 7]: application 6 is Jellyfin, property 7 is "Last view date", which Jellyfin sets only when a user has
  watched to the end (its played threshold), not when playback is only started.
- action 18 is EXISTS. Others: 7 IN_LAST, 5 BEFORE (both take customVal {"ruleTypeId": 0, "value": "<seconds>"}).
- arrAction 0 is DELETE: for an episode rule group, "Unmonitor and delete episode" in Sonarr; for a movie rule group,
  "Delete", which removes the film from Radarr along with its files (asking for it again in Seerr adds it back).
  Anything Sonarr or Radarr doesn't know (NRK downloads) is deleted through Jellyfin instead, if Jellyfin matched it to
  a TVDB or TMDB id.
- "arr" is which of Sonarr or Radarr the group acts through. Each group is applied to every Jellyfin library of its
  "library_type" (one Maintainerr rule group per library, named "<name> (<library>)"), or only to those listed in an
  optional "libraries".
"""

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE = os.environ.get("MAINTAINERR_URL", "http://maintainerr:6246").rstrip("/") + "/api"
JELLYFIN_URL = os.environ["JELLYFIN_URL"]
JELLYFIN_API_KEY = os.environ["JELLYFIN_API_KEY"]
SONARR_URL = os.environ["SONARR_URL"]
SONARR_API_KEY = os.environ["SONARR_API_KEY"]
RADARR_URL = os.environ["RADARR_URL"]
RADARR_API_KEY = os.environ["RADARR_API_KEY"]
CONFIG = os.environ.get("CONFIG", "/config/rules.json")


def call(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(BASE + path, data=data, method=method, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read()
    except urllib.error.HTTPError as err:
        sys.exit(f"{method} {path} failed: HTTP {err.code} {err.read().decode(errors='replace')}")
    result = json.loads(raw) if raw else None
    # Maintainerr answers many writes with 200 and {"code": 0, "message": ...} when it refuses them.
    if method != "GET" and isinstance(result, dict) and result.get("code") == 0:
        sys.exit(f"{method} {path} was refused: {result.get('message')}")
    return result


def wait_for_api():
    for _ in range(60):
        try:
            with urllib.request.urlopen(BASE + "/settings/version", timeout=5):
                return
        except Exception:
            time.sleep(5)
    sys.exit("Maintainerr's API didn't answer within 5 minutes")


def configure_jellyfin():
    current = call("GET", "/settings/jellyfin")
    if current.get("jellyfin_url") == JELLYFIN_URL and current.get("jellyfin_api_key") == JELLYFIN_API_KEY:
        print("Jellyfin: unchanged")
        return
    call("POST", "/settings/jellyfin", {"jellyfin_url": JELLYFIN_URL, "jellyfin_api_key": JELLYFIN_API_KEY})
    print("Jellyfin: saved")


def configure_arr(kind, name, url, api_key):
    """Adds or updates the Sonarr or Radarr server called `name`, and returns its id in Maintainerr."""
    wanted = {"serverName": name, "url": url, "apiKey": api_key}
    servers = call("GET", f"/settings/{kind}") or []
    existing = next((s for s in servers if s.get("serverName") == name), None)
    if existing is None:
        call("POST", f"/settings/{kind}", wanted)
        print(f"{name}: added")
    elif existing.get("url") != url or existing.get("apiKey") != api_key:
        call("PUT", f"/settings/{kind}/{existing['id']}", wanted)
        print(f"{name}: updated")
    else:
        print(f"{name}: unchanged")
    servers = call("GET", f"/settings/{kind}")
    return next(s["id"] for s in servers if s.get("serverName") == name)


def configure_jobs(jobs):
    call("PATCH", "/settings", jobs)
    print(f"Schedules: {jobs}")


def find_libraries(library_type, titles=None):
    """Every Jellyfin library of this type, or only those named in `titles`."""
    libraries = [lib for lib in call("GET", "/media-server/libraries") if lib.get("type") == library_type]
    if titles:
        missing = set(titles) - {lib.get("title") for lib in libraries}
        if missing:
            found = ", ".join(lib.get("title", "?") for lib in libraries) or "none"
            sys.exit(f"No {library_type} library called {', '.join(sorted(missing))}; found: {found}")
        libraries = [lib for lib in libraries if lib.get("title") in titles]
    if not libraries:
        sys.exit(f"Jellyfin has no {library_type} library")
    return libraries


def configure_rule_group(group, arr_ids, rule_groups):
    """Creates or updates one rule group per library, named "<group name> (<library name>)"."""
    for library in find_libraries(group["library_type"], group.get("libraries")):
        name = f"{group['name']} ({library['title']})"
        body = {
            "name": name,
            "description": group["description"],
            "libraryId": library["id"],
            "dataType": group["dataType"],
            "isActive": True,
            "useRules": True,
            "arrAction": group["arrAction"],
            "rules": group["rules"],
            "collection": {"deleteAfterDays": group["deleteAfterDays"]},
        }
        if group.get("arr"):
            body[f"{group['arr']}SettingsId"] = arr_ids[group["arr"]]
        existing = next((g for g in rule_groups if g.get("name") == name), None)
        if existing is None:
            call("POST", "/rules", body)
            print(f"Rule group '{name}': created")
        else:
            call("PUT", "/rules", {"id": existing["id"], **body})
            print(f"Rule group '{name}': updated")


ARR_JELLYFIN_EVENTS = [
    "onDownload", "onUpgrade", "onImportComplete", "onRename",
    "onSeriesDelete", "onEpisodeFileDelete", "onEpisodeFileDeleteForUpgrade",
    "onMovieDelete", "onMovieFileDelete", "onMovieFileDeleteForUpgrade",
]


def arr_call(url, api_key, method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(
        url.rstrip("/") + "/api/v3" + path, data=data, method=method,
        headers={"Content-Type": "application/json", "X-Api-Key": api_key},
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read()
    except urllib.error.HTTPError as err:
        sys.exit(f"{method} {url}{path} failed: HTTP {err.code} {err.read().decode(errors='replace')}")
    return json.loads(raw) if raw else None


def configure_arr_jellyfin_connection(app, url, api_key):
    """Adds or updates Sonarr's or Radarr's "Emby / Jellyfin" connection, named "Jellyfin", which tells Jellyfin to
    update the library at the file's path when they import, rename or delete something. Both see the media at the same
    /data path as Jellyfin, so no path mapping is needed."""
    jellyfin = urllib.parse.urlsplit(JELLYFIN_URL)
    values = {
        "host": jellyfin.hostname, "port": jellyfin.port or 8096, "useSsl": jellyfin.scheme == "https", "urlBase": "",
        "apiKey": JELLYFIN_API_KEY, "notify": False, "updateLibrary": True, "mapFrom": "", "mapTo": "",
    }
    existing = next((n for n in arr_call(url, api_key, "GET", "/notification") if n.get("name") == "Jellyfin"), None)
    if existing is None:
        schema = arr_call(url, api_key, "GET", "/notification/schema")
        existing = next(n for n in schema if n.get("implementation") == "MediaBrowser")
        existing["name"] = "Jellyfin"
    wanted = dict(existing)
    wanted["fields"] = [{**f, "value": values[f["name"]]} if f["name"] in values else f for f in existing["fields"]]
    for event in ARR_JELLYFIN_EVENTS:
        if event in wanted and wanted.get("supports" + event[0].upper() + event[1:], True):
            wanted[event] = True
    wanted["tags"] = existing.get("tags") or []
    if "id" not in existing:
        arr_call(url, api_key, "POST", "/notification", wanted)
        print(f"{app} Jellyfin connection: added")
    elif wanted != existing:
        arr_call(url, api_key, "PUT", f"/notification/{existing['id']}", wanted)
        print(f"{app} Jellyfin connection: updated")
    else:
        print(f"{app} Jellyfin connection: unchanged")


def main():
    with open(CONFIG, encoding="utf-8") as f:
        config = json.load(f)
    wait_for_api()
    configure_jellyfin()
    arr_ids = {
        "sonarr": configure_arr("sonarr", "Sonarr", SONARR_URL, SONARR_API_KEY),
        "radarr": configure_arr("radarr", "Radarr", RADARR_URL, RADARR_API_KEY),
    }
    configure_arr_jellyfin_connection("Sonarr", SONARR_URL, SONARR_API_KEY)
    configure_arr_jellyfin_connection("Radarr", RADARR_URL, RADARR_API_KEY)
    configure_jobs(config["jobs"])
    rule_groups = call("GET", "/rules") or []
    for group in config["rule_groups"]:
        configure_rule_group(group, arr_ids, rule_groups)


if __name__ == "__main__":
    main()
