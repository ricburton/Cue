#!/usr/bin/env python3
"""Compare every public video ID across Cue's deployed web apps and optional native snapshots."""
import argparse
import concurrent.futures
import json
import subprocess
import sys
from pathlib import Path

ORIGIN = "https://cue-media.ricburton.com/catalog.json"
JUKEBOX = "https://cuemix.app"
LIBRARY = "https://cue-library.robotics-news.workers.dev"


def request(url):
    return json.loads(subprocess.check_output(
        ["curl", "--fail", "--silent", "--show-error", "--location", "--max-time", "30", url]
    ))


def videos(catalog):
    items = catalog.get("catalog", catalog)["items"]
    values = [entry for entry in items if entry["kind"] == "video"]
    by_id = {v["id"]: (v["sha256"], v["byteSize"], v["url"]) for v in values}
    if not values or len(by_id) != len(values):
        raise ValueError("Missing videos or duplicate video IDs")
    return by_id


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("snapshot", type=Path, nargs="*", help="Optional saved native catalog files")
    args = parser.parse_args()
    urls = [ORIGIN, JUKEBOX + "/catalog.json", LIBRARY + "/catalog.json", JUKEBOX + "/health", LIBRARY + "/health"]
    with concurrent.futures.ThreadPoolExecutor() as pool:
        origin, site, library, health, private_health = pool.map(request, urls)
    expected = videos(origin)
    for label, catalog in [("CueMix", site), ("Cue Library", library)]:
        if videos(catalog) != expected:
            sys.exit(f"{label} differs from the published video catalog")
        print(f"{label} lists all {len(expected)} published videos.")
    for path in args.snapshot:
        actual = videos(json.loads(path.read_bytes()))
        # Native snapshots can also retain withdrawn videos verified for offline playback.
        if any(actual.get(key) != value for key, value in expected.items()):
            sys.exit(f"{path} is missing a current published video or version")
        print(f"{path.name} contains all {len(expected)} current videos.")
    if health.get("status") != "ok" or health.get("videoItems") != len(expected) or not health.get("videoRanges"):
        sys.exit("Public video health check failed")
    if private_health.get("status") != "ok":
        sys.exit("Private library health check failed")


if __name__ == "__main__":
    main()
