#!/usr/bin/env python3
"""Connect Cue for Mac to a moments server without typing the key.

    python3 infrastructure/moments/moments_server.py new-key --root DIR --endpoint https://host \\
        | python3 scripts/moments-provision-mac.py [--bundle-id Explore.Cue.Mac]

Writes CueMomentsProvisioning.json (owner-only) into the sandboxed app's Application
Support. On its next launch or activation Cue saves the connection to the Keychain,
reads it back and deletes the file. Nothing is sent anywhere by this script.
"""
import argparse
import json
import os
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--bundle-id", default="Explore.Cue.Mac")
    args = parser.parse_args()
    connection = json.load(sys.stdin)
    endpoint, token = connection.get("endpoint", ""), connection.get("token", "")
    url = urlsplit(endpoint)
    # Same rules the app enforces (MomentsSyncConnection.validatedURL).
    if url.scheme != "https" or not url.hostname or url.username or url.query or url.fragment:
        sys.exit("endpoint must be a plain https URL")
    if not re.fullmatch(r"[A-Za-z0-9_-]{43,128}", token):
        sys.exit("token must be 43-128 characters of A-Z a-z 0-9 _ -")
    support = Path.home() / "Library/Containers" / args.bundle_id / "Data/Library/Application Support"
    if not support.is_dir():
        sys.exit(f"{support} not found: launch Cue for Mac once first")
    target = support / "CueMomentsProvisioning.json"
    fd = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as handle:
        json.dump({"endpoint": endpoint, "token": token}, handle)
    print(f"Wrote {target}. Switch to Cue (or relaunch it) to connect.")


if __name__ == "__main__":
    main()
