#!/usr/bin/env python3
"""Reconcile explicitly supplied Cue phone/Simulator inventories for private backup.

Only selected files and exported app metadata are read. SHA-256 is computed from
exact masters; source files are never renamed, remuxed, or modified. Sensitive
preferences and security-scoped bookmark payloads never enter cloud snapshots.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import tempfile


def atomic_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=".reconcile-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as output:
            json.dump(value, output, indent=2, ensure_ascii=False, allow_nan=False)
            output.write("\n")
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def read_json(path):
    return json.loads(Path(path).read_text())


def decoded_preferences(path):
    with open(path, "rb") as source:
        raw = plistlib.load(source)
    result = {}
    # Explicit allowlist: raw prefs can contain OAuth tokens and sandbox grants.
    for key in ("savedVideoIdentifiers", "savedAudioFiles", "videoBookmarks", "playbackProgress", "lastPlaybackState"):
        value = raw.get(key)
        if isinstance(value, (bytes, str)):
            value = json.loads(value)
        if value is not None:
            result[key] = value
    return result


def pick(value, keys):
    return {key: value[key] for key in keys if key in value}


def safe_preferences(preferences):
    return {
        "savedVideoIdentifiers": preferences.get("savedVideoIdentifiers", []),
        "audioFiles": [pick(item, ("id", "title", "artist", "duration", "importedAt", "sourceType"))
                       for item in preferences.get("savedAudioFiles", [])],
        "bookmarks": [pick(item, ("id", "videoIdentifier", "timestamp", "note", "createdAt", "sortIndex"))
                      for item in preferences.get("videoBookmarks", [])],
        "playbackProgress": preferences.get("playbackProgress", {}),
        "lastPlaybackState": pick(preferences.get("lastPlaybackState", {}),
                                  ("identifier", "source", "position", "timestamp", "wasPlaying")),
    }


def identity(path):
    stat = path.stat()
    return {"bytes": stat.st_size, "device": stat.st_dev, "inode": stat.st_ino,
            "mtimeNS": stat.st_mtime_ns, "ctimeNS": stat.st_ctime_ns}


def hash_selected(path, expected_bytes, cache, cache_path):
    before = identity(path)
    if not path.is_file() or before["bytes"] != expected_bytes:
        raise ValueError("Selected master is missing, incomplete, or changed")
    previous = cache.get(str(path))
    if previous and previous.get("identity") == before:
        return previous["sha256"]
    sha = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(4 * 1024 * 1024), b""):
            sha.update(block)
    if identity(path) != before:
        raise ValueError("Selected master changed during hashing")
    digest = sha.hexdigest()
    cache[str(path)] = {"identity": before, "sha256": digest}
    atomic_json(cache_path, cache)
    return digest


def normalized_title(value):
    return " ".join(value.casefold().split())


def reconcile(args):
    output = Path(args.output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    phone = Path(args.phone_root).resolve()
    library = read_json(phone / "Library.json")
    phone_prefs = decoded_preferences(phone / "Explore.Cue.plist")
    sim_prefs = decoded_preferences(args.sim_preferences)
    cache_path = output / "hash-cache.json"
    cache = read_json(cache_path) if cache_path.exists() else {}
    sources = []
    for kind, inventory_path in (("video", args.sim_video_inventory), ("audio", args.sim_audio_inventory)):
        for item in read_json(inventory_path):
            filename = item.get("originalFilename") or Path(item["path"]).name
            photo_id = next((value for value in sim_prefs.get("savedVideoIdentifiers", [])
                             if value.split("/")[0] == item["id"]), None) if kind == "video" else None
            sources.append({"id": "simulator-" + kind + "-" + item["id"], "origin": "simulator",
                            "kind": kind, "sourceID": item["id"], "photoIdentifier": photo_id,
                            "title": item.get("title") or filename, "duration": item["duration"],
                            "originalFilename": filename, "sourceRelativePath": kind + "/" + Path(item["path"]).name,
                            "path": str(Path(item["path"]).resolve()), "byteSize": item["bytes"],
                            "fileExtension": Path(item["path"]).suffix.lower().lstrip(".")})
    for kind, key, folder in (("video", "videos", "Videos"), ("audio", "audioFiles", "Audio")):
        for item in library[key]:
            filename = item["fileName"]
            if Path(filename).name != filename:
                raise ValueError("App library filename must be relative, without folders")
            extension = "mp4" if filename.endswith(".public.mpeg-4") else Path(filename).suffix.lower().lstrip(".")
            sources.append({"id": "phone-" + kind + "-" + item["id"], "origin": "phone-app-owned",
                            "kind": kind, "sourceID": item["id"], "photoIdentifier": item.get("originalAssetIdentifier"),
                            "title": item.get("title") or item.get("originalName") or filename,
                            "duration": item["duration"], "originalFilename": item.get("originalName") or filename,
                            "sourceRelativePath": "Documents/" + folder + "/" + filename,
                            "path": str(phone / folder / filename), "byteSize": item["fileSize"], "fileExtension": extension})
    references, selection, by_sha = [], [], {}
    for source in sources:
        safe = {key: value for key, value in source.items() if key != "path"}
        path = Path(source["path"])
        if source["origin"] == "phone-app-owned":
            # A size match alone is insufficient while devicectl still owns a file.
            export = read_json(phone / "export-report.json") if (phone / "export-report.json").exists() else []
            copied = any(row.get("id") == source["sourceID"] and row.get("status") in ("copied", "present") for row in export)
            if not copied:
                safe["status"] = "awaiting-export"
                references.append(safe)
                continue
        try:
            sha = hash_selected(path, source["byteSize"], cache, cache_path)
        except (OSError, ValueError) as error:
            safe.update(status="unavailable", error=str(error))
            references.append(safe)
            continue
        key = "originals/" + sha + "." + source["fileExtension"]
        safe.update(status="hashed-local-master", sha256=sha, originalKey=key)
        references.append(safe)
        by_sha.setdefault(sha, []).append(safe)
        selection.append({"id": source["id"], "kind": source["kind"], "title": source["title"],
                          "path": str(path), "fileExtension": source["fileExtension"]})
        print(json.dumps({"event": "hashed", "id": source["id"], "bytes": source["byteSize"], "sha256": sha}), flush=True)
    phone_originals = {item["originalAssetIdentifier"]: "phone-video-" + item["id"] for item in library["videos"]}
    missing = [identifier for identifier in phone_prefs.get("savedVideoIdentifiers", []) if identifier not in phone_originals]
    photo_mapping = [{"photoIdentifier": identifier, "masterReference": phone_originals.get(identifier),
                      "status": "mapped-app-owned-master" if identifier in phone_originals else "no-app-owned-master-export"}
                     for identifier in phone_prefs.get("savedVideoIdentifiers", [])]
    audio_mapping = []
    for current in phone_prefs.get("savedAudioFiles", []):
        candidates = [item for item in references if item["kind"] == "audio" and item["origin"] == "phone-app-owned"
                      and normalized_title(item["title"]) == normalized_title(current["title"])
                      and abs(item["duration"] - current["duration"]) < .01]
        hashes = sorted({item["sha256"] for item in candidates if "sha256" in item})
        audio_mapping.append({"currentAudioID": current["id"], "title": current["title"],
                              "candidateMasterReferences": [item["id"] for item in candidates], "candidateSHA256": hashes,
                              "evidence": "Matching title and duration in the app-owned library; current security-scoped URL is not reopened."})
    metadata = {"schemaVersion": 1, "scope": "Explicit Cue phone and Simulator app-associated libraries only",
                "phoneCurrent": safe_preferences(phone_prefs), "simulatorCurrent": safe_preferences(sim_prefs),
                "phoneAppOwnedLibrary": {"version": library.get("version"),
                    "videos": [pick(item, ("id", "originalAssetIdentifier", "fileName", "duration", "fileSize", "importedAt", "originalName")) for item in library["videos"]],
                    "audioFiles": [pick(item, ("id", "title", "fileName", "duration", "fileSize", "importedAt", "artist")) for item in library["audioFiles"]]},
                "masters": references, "photoIdentifierToMaster": photo_mapping, "currentAudioToMasterCandidates": audio_mapping,
                "excluded": ["OAuth/access tokens", "security-scoped fileBookmarkData", "absolute sandbox paths", "credentials", "artworkData"]}
    # Defensive serialized check supplements the explicit field allowlist. Only the
    # exclusion labels above may mention forbidden field names, never their values.
    check = dict(metadata)
    check.pop("excluded")
    serialized = json.dumps(check, ensure_ascii=False)
    for forbidden in ('"fileBookmarkData"', '"soundcloud_access_token"', '"accessToken"', '"refreshToken"', '"password"', '/Users/', '/var/mobile/'):
        if forbidden in serialized:
            raise ValueError("Sanitized snapshot unexpectedly contains forbidden data: " + forbidden)
    metadata_path = output / "library-metadata.json"
    atomic_json(metadata_path, metadata)
    atomic_json(output / "selection.json", {"items": selection, "metadata": [{"name": "cue-library-metadata", "path": str(metadata_path)}]})
    unique = [items[0] for items in by_sha.values()]
    summary = {"sourceReferences": len(sources), "readableReferences": len(selection), "uniqueMediaSHA256": len(unique),
               "logicalBytes": sum(item["byteSize"] for item in references if "sha256" in item),
               "uniqueMediaBytes": sum(item["byteSize"] for item in unique),
               "unavailableReferences": [pick(item, ("id", "status", "error", "byteSize")) for item in references if "sha256" not in item],
               "phonePhotosReferences": len(phone_prefs.get("savedVideoIdentifiers", [])), "phonePhotosMapped": len(photo_mapping) - len(missing),
               "phonePhotosMissingIDs": missing, "phoneCurrentAudioReferences": len(phone_prefs.get("savedAudioFiles", [])),
               "phoneBookmarks": len(phone_prefs.get("videoBookmarks", [])), "simulatorBookmarks": len(sim_prefs.get("videoBookmarks", [])),
               "duplicateGroups": [{"sha256": sha, "references": [item["id"] for item in items], "byteSize": items[0]["byteSize"]}
                                   for sha, items in by_sha.items() if len(items) > 1],
               "proof": "Local stable-size SHA256 only; this reconciliation does not upload or prove a cloud backup."}
    atomic_json(output / "reconciliation.json", summary)
    print(json.dumps({key: value for key, value in summary.items() if key not in ("duplicateGroups", "phonePhotosMissingIDs", "unavailableReferences")}, indent=2), flush=True)
    return summary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--phone-root", required=True)
    parser.add_argument("--sim-video-inventory", required=True)
    parser.add_argument("--sim-audio-inventory", required=True)
    parser.add_argument("--sim-preferences", required=True)
    parser.add_argument("--output", required=True)
    reconcile(parser.parse_args())


if __name__ == "__main__":
    main()
