"""Owner-only localhost queue for explicit media imports and private Cue backups.

The helper runs outside the app sandbox. Each job runs in a child process, so
cancel stops downloads, ffmpeg and upload workers without deleting any masters.
No account cookies, transcoding or public publishing is used. Explicit playlists
expand into at most 500 single-file jobs using the same verified backup flow.
"""
from __future__ import annotations

import argparse
import contextlib
import copy
from datetime import datetime, timezone
import fcntl
import hashlib
import itertools
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import math
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import stat
import subprocess
import sys
import threading
import time
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, urljoin, urlsplit
from urllib.request import HTTPRedirectHandler, HTTPSHandler, ProxyHandler, Request, build_opener
import uuid

import catalog
from incremental import load_credentials

GIB = 1024 ** 3
MAX_REQUEST = 32 * 1024
MAX_PLAYLIST = 500
VIDEO_ID = re.compile(r"^[A-Za-z0-9_-]{11}$")
ACTIVE = {"queued", "resolving", "downloading", "downloaded", "backingUp"}
PUBLIC_FIELDS = {"id", "url", "videoID", "title", "phase", "progress", "localPath",
                 "duration", "error", "backupVersion", "createdAt", "updatedAt", "provider", "kind", "trackID",
                 "childIDs", "parentIDs", "independentlyRequested", "totalCount", "localCount", "completedCount", "failedCount", "unavailableCount"}
SOUNDCLOUD_HOSTS = {"soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"}
SOUNDCLOUD_SHORT_HOSTS = {"on.soundcloud.com", "soundcloud.app.goo.gl"}
AUDIO_EXTENSIONS = {"m4a", "mp3", "wav", "aif", "aiff", "aac", "flac", "caf"}
# yt-dlp chooses the highest quality within these native macOS-compatible codecs.
# FFmpegMerger copies the original encoded streams; it does not transcode them.
FORMAT = "bestvideo[ext=mp4][vcodec^=avc1]+bestaudio[ext=m4a][acodec^=mp4a]/best[ext=mp4][vcodec^=avc1][acodec^=mp4a]"


class ImportErrorSafe(ValueError):
    """Only deliberately user-facing errors may cross the localhost API."""


def now():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def normalize_url(value):
    if not isinstance(value, str) or not 0 < len(value) <= 4096:
        raise ImportErrorSafe("Paste a YouTube video URL.")
    value = value.strip()
    if re.search(r"[\x00-\x20\x7f]", value):
        raise ImportErrorSafe("Paste a valid YouTube video URL.")
    try:
        parsed = urlsplit(value)
        if parsed.scheme not in ("https", "http") or parsed.username or parsed.password or parsed.port:
            raise ValueError()
        host = parsed.hostname
        query = parse_qs(parsed.query, max_num_fields=100)
    except ValueError:
        raise ImportErrorSafe("Paste a valid YouTube video URL.") from None
    identifier = None
    if host in ("youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"):
        if parsed.path == "/watch" and len(query.get("v", [])) == 1:
            identifier = query["v"][0]
        elif re.fullmatch(r"/(shorts|live)/[A-Za-z0-9_-]{11}/?", parsed.path):
            identifier = parsed.path.split("/")[2]
    elif host in ("youtu.be", "www.youtu.be"):
        identifier = parsed.path.removeprefix("/").removesuffix("/")
    if not identifier or not VIDEO_ID.fullmatch(identifier):
        raise ImportErrorSafe("Use a YouTube video, Shorts or recorded live-video URL.")
    return "https://www.youtube.com/watch?v=" + identifier, identifier


def soundcloud_url(value, allow_short=True, allow_playlist=False):
    """Validate before any request; return a tracking-free HTTPS URL and its host."""
    if not isinstance(value, str) or not 0 < len(value) <= 4096:
        raise ImportErrorSafe("Paste a SoundCloud track URL.")
    value = value.strip()
    try:
        parsed = urlsplit(value)
        if (re.search(r"[\x00-\x20\x7f]", value) or parsed.scheme not in ("https", "http")
                or parsed.username or parsed.password or parsed.port):
            raise ValueError()
        query = parse_qs(parsed.query, max_num_fields=100)
        if any(k.lower() in ("secret_token", "token", "oauth_token") for k in query):
            raise ValueError()
    except ValueError:
        raise ImportErrorSafe("Use a public SoundCloud track URL.") from None
    host = parsed.hostname
    if host in SOUNDCLOUD_SHORT_HOSTS and allow_short:
        if not re.fullmatch(r"/[A-Za-z0-9_-]{1,128}/?", parsed.path):
            raise ImportErrorSafe("Use a standard SoundCloud share link.")
        return "https://" + host + parsed.path.rstrip("/"), host
    parts = parsed.path.strip("/").split("/")
    reserved_users = {"you", "discover", "charts", "stations", "stream", "search", "upload",
                      "messages", "settings", "people", "tags", "popular", "pro", "subscriptions"}
    reserved_tracks = {"sets", "tracks", "albums", "likes", "reposts", "spotlight", "comments", "followers", "following"}
    playlist = allow_playlist and len(parts) == 3 and parts[1].lower() == "sets"
    if (host not in SOUNDCLOUD_HOSTS or (len(parts) != 2 and not playlist)
            or any(not re.fullmatch(r"[A-Za-z0-9_-]{1,200}", p) for p in parts)
            or parts[0].lower() in reserved_users or (not playlist and parts[1].lower() in reserved_tracks)):
        raise ImportErrorSafe("Choose one public SoundCloud track; profiles and playlists are not supported.")
    return "https://soundcloud.com/" + "/".join(p.lower() for p in parts), "soundcloud.com"


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def resolve_soundcloud_url(value, request_redirect=None, allow_playlist=False):
    url, host = soundcloud_url(value, allow_playlist=allow_playlist)
    if request_redirect is None:
        opener = build_opener(ProxyHandler({}), HTTPSHandler(context=catalog.tls_context()), NoRedirect())

        def request_redirect(source):
            try:
                with opener.open(Request(source, headers={"User-Agent": "CueMediaImporter/1.0"}), timeout=8):
                    return None
            except HTTPError as error:
                try:
                    if error.code in (301, 302, 303, 307, 308):
                        return error.headers.get("Location")
                    raise ImportErrorSafe("SoundCloud could not resolve this share link. Paste its full track URL.") from None
                finally:
                    error.close()
            except (URLError, OSError):
                raise ImportErrorSafe("SoundCloud share link could not be reached. Paste its full track URL or retry.") from None

    for _ in range(3):
        if host == "soundcloud.com":
            return url
        location = request_redirect(url)
        if not location:
            raise ImportErrorSafe("SoundCloud did not return a track URL. Paste the full track URL.")
        # Every hop is validated before it is requested; never follow an external redirect.
        url, host = soundcloud_url(urljoin(url, location), allow_playlist=allow_playlist)
    if host == "soundcloud.com":
        return url
    raise ImportErrorSafe("SoundCloud share link redirects too many times. Paste the full track URL.")


def normalize_import_url(value):
    try:
        host = urlsplit(value.strip()).hostname if isinstance(value, str) else None
    except ValueError:
        host = None
    if host in SOUNDCLOUD_HOSTS | SOUNDCLOUD_SHORT_HOSTS:
        url = resolve_soundcloud_url(value, allow_playlist=True)
        kind = "playlist" if len(urlsplit(url).path.strip("/").split("/")) == 3 else "audio"
        return url, hashlib.sha256(url.encode()).hexdigest(), "soundcloud", kind
    if host in {"youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be", "www.youtu.be"}:
        parsed = urlsplit(value.strip())
        try:
            query = parse_qs(parsed.query, max_num_fields=100)
            if "list" in query:
                if (parsed.scheme not in ("https", "http") or parsed.username or parsed.password or parsed.port
                        or re.search(r"[\x00-\x20\x7f]", value.strip()) or len(value) > 4096
                        or len(query["list"]) != 1 or not re.fullmatch(r"[A-Za-z0-9_-]{10,128}", query["list"][0])):
                    raise ValueError()
                if host in ("youtu.be", "www.youtu.be"):
                    normalize_url(value)
                elif parsed.path not in ("/playlist", "/watch"):
                    raise ValueError()
                identifier = query["list"][0]
                return "https://www.youtube.com/playlist?list=" + identifier, identifier, "youtube", "playlist"
        except ValueError:
            raise ImportErrorSafe("Paste a valid YouTube playlist URL.") from None
    url, identifier = normalize_url(value)
    return url, identifier, "youtube", "video"


def normalize_playlist_entry(entry, provider):
    """Never allow playlist metadata to change provider, recurse or choose an extractor."""
    if entry is None:
        return None
    if not isinstance(entry, dict) or entry.get("unavailable") is True:
        return None
    fallback = str(entry.get("url") or entry.get("id") or "Playlist item").rsplit("/", 1)[-1].replace("-", " ")
    title = clean_title(entry.get("title"), fallback)
    if (entry.get("availability") not in (None, "public", "unlisted")
            or entry.get("_type") in ("playlist", "multi_video")
            or title.lower() in ("[private video]", "[deleted video]", "private video", "deleted video")):
        return None
    try:
        url = entry.get("url") or entry.get("webpage_url")
        if provider == "youtube":
            if entry.get("ie_key", "Youtube").lower() != "youtube":
                return None
            # Flat YouTube metadata may expose only a video identifier.
            if VIDEO_ID.fullmatch(str(url or "")):
                url = "https://www.youtube.com/watch?v=" + url
            url, identifier = normalize_url(url)
            if entry.get("id") and str(entry["id"]) != identifier:
                return None
            return {"url": url, "videoID": identifier, "title": title, "provider": provider, "kind": "video"}
        if provider == "soundcloud":
            if entry.get("ie_key", "Soundcloud").lower() != "soundcloud":
                return None
            url, _ = soundcloud_url(url, allow_short=False)
            result = {"url": url, "videoID": hashlib.sha256(url.encode()).hexdigest(), "title": title,
                      "provider": provider, "kind": "audio"}
            if entry.get("trackID") or entry.get("id"):
                identifier = str(entry.get("trackID") or entry["id"])
                if not re.fullmatch(r"[0-9]{1,24}", identifier):
                    return None
                result["trackID"] = identifier
            return result
    except (ImportErrorSafe, ValueError, TypeError, AttributeError):
        return None
    return None


def expand_playlist(job, config, emit, downloader_factory=None):
    if downloader_factory is None:
        from yt_dlp import YoutubeDL
        downloader_factory = YoutubeDL
    options = {"extract_flat": True, "lazy_playlist": True, "playlistend": MAX_PLAYLIST + 1,
               "skip_download": True, "quiet": True, "no_warnings": True, "logger": QuietLogger(),
               "cachedir": False, "ignoreerrors": False, "socket_timeout": 30, "retries": 3,
               "cookiefile": None, "cookiesfrombrowser": None, "usenetrc": False,
               "username": None, "password": None}
    provider = job.get("provider", "youtube")
    extractor = "SoundcloudSet" if provider == "soundcloud" else "YoutubeTab"
    with downloader_factory(options) as downloader:
        # process=False forbids automatic entry extraction, external redirects and downloads.
        info = downloader.extract_info(job["url"], download=False, process=False, ie_key=extractor)
        if not isinstance(info, dict) or info.get("_type") != "playlist" or info.get("entries") is None:
            raise ImportErrorSafe("The service did not return a public playlist.")
        if provider == "youtube" and info.get("id") and info["id"] != job["videoID"]:
            raise ImportErrorSafe("YouTube returned a different playlist. Paste its explicit playlist URL.")
        count = info.get("playlist_count") or info.get("n_entries") or info.get("track_count")
        if type(count) is int and count > MAX_PLAYLIST:
            raise ImportErrorSafe("This playlist exceeds 500 items. Split it into smaller playlists before importing.")
        entries = list(itertools.islice(info["entries"], MAX_PLAYLIST + 1))
        if len(entries) > MAX_PLAYLIST:
            raise ImportErrorSafe("This playlist exceeds 500 items. Split it into smaller playlists before importing.")
        sanitized = []
        for entry in entries:
            if (provider == "soundcloud" and isinstance(entry, dict) and entry.get("ie_key") == "Soundcloud"
                    and re.fullmatch(r"https://api-v2\.soundcloud\.com/tracks/[0-9]{1,24}", str(entry.get("url", "")))):
                try:
                    resolved = downloader.extract_info(entry["url"], download=False, process=False, ie_key="Soundcloud")
                    entry = {**resolved, "url": resolved.get("webpage_url"), "ie_key": "Soundcloud"}
                except Exception:
                    entry = None
            sanitized.append(normalize_playlist_entry(entry, provider))
        # If the provider exposes a larger public count than its entries, retain
        # the unavailable positions in the result rather than falsely completing.
        if type(count) is int and count > len(sanitized):
            sanitized.extend([None] * (count - len(sanitized)))
        if not sanitized:
            raise ImportErrorSafe("This playlist is empty or unavailable.")
        emit({"_playlistEntries": sanitized, "title": clean_title(info.get("title"), "Playlist")})


def private_json(path, value):
    catalog.atomic_json(path, value)  # mkstemp is owner-only, including before rename.
    Path(path).chmod(0o600)
    sync_directory(Path(path).parent)


def sync_directory(path):
    descriptor = os.open(path, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def private_directory(path):
    path = Path(path).expanduser()
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    if path.is_symlink() or path.stat().st_uid != os.getuid():
        raise ImportErrorSafe("The import folder must belong to the current user.")
    path.chmod(0o700)
    return path.resolve()


def clean_title(value, fallback):
    value = value if isinstance(value, str) else fallback
    return " ".join("".join(c if c.isprintable() else " " for c in value).split())[:300] or fallback


def backup_configured(config):
    try:
        spec = catalog.read_json(config["backupConfig"])["backup"]
        path = Path(config["backupEnvFile"])
        info = path.lstat()
        return bool(catalog.https_url(spec["endpointURL"]) and spec["bucket"]
                    and stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                    and not stat.S_IMODE(info.st_mode) & 0o077)
    except (KeyError, OSError, ValueError, TypeError):
        return False


def limits(config):
    values = [config.get("maxDownloadBytes", 10 * GIB), config.get("minFreeBytes", 2 * GIB),
              config.get("maxDurationSeconds", 12 * 3600)]
    if any(type(v) is not int or v <= 0 for v in values):
        raise ImportErrorSafe("The import size and duration limits must be positive integers.")
    return values


def verify_media(path, config):
    ffmpeg = Path(config.get("ffmpegPath", "/opt/homebrew/bin/ffmpeg"))
    probe = config.get("ffprobePath", str(ffmpeg.with_name("ffprobe")))
    try:
        result = subprocess.run([probe, "-v", "error", "-show_entries",
                                 "stream=codec_type,codec_name:format=duration", "-of", "json", str(path)],
                                capture_output=True, check=True, timeout=60)
        media = json.loads(result.stdout)
        streams = media["streams"]
        duration = float(media["format"]["duration"])
        if (not any(s.get("codec_type") == "video" and s.get("codec_name") == "h264" for s in streams)
                or any(s.get("codec_type") == "audio" and s.get("codec_name") != "aac" for s in streams)
                or not math.isfinite(duration) or not 0 < duration <= limits(config)[2]):
            raise ValueError()
        return duration
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        raise ImportErrorSafe("The downloaded video could not be verified as a playable MP4.") from None


class QuietLogger:
    # Downloader messages can include expiring media URLs; never persist them.
    def debug(self, message):
        pass
    info = warning = error = debug


def soundcloud_preview(fmt):
    markers = " ".join(str(fmt.get(k) or "").lower() for k in ("format_id", "format_note", "url"))
    return ("preview" in markers or re.search(r"/playlist/0/30/", markers) is not None
            or fmt.get("is_preview") is True or fmt.get("snipped") is True
            or (isinstance(fmt.get("preference"), (float, int)) and fmt["preference"] <= -10))


def soundcloud_format(context):
    # yt-dlp supplies formats sorted worst to best. The download entry is the
    # unmodified public original; prefer it over all derived streaming encodes.
    candidates = [f for f in context.get("formats", [])
                  if f.get("ext") in AUDIO_EXTENSIONS and f.get("vcodec") == "none"
                  and not soundcloud_preview(f) and not f.get("has_drm")
                  and "premium" not in str(f.get("format_note", "")).lower()]
    originals = [f for f in candidates if f.get("format_id") == "download" or f.get("format_note") == "Original"]
    if not candidates:
        raise ImportErrorSafe("SoundCloud has no full public audio format that this Mac can play. Previews are not imported.")
    yield (originals or candidates)[-1]


def verify_audio(path, config, expected_duration=None):
    ffmpeg = Path(config.get("ffmpegPath", "/opt/homebrew/bin/ffmpeg"))
    probe = config.get("ffprobePath", str(ffmpeg.with_name("ffprobe")))
    try:
        result = subprocess.run([probe, "-v", "error", "-show_entries",
                                 "stream=codec_type,codec_name:stream_disposition=attached_pic:format=duration,format_name",
                                 "-of", "json", str(path)], capture_output=True, check=True, timeout=60)
        media = json.loads(result.stdout)
        audio = [s for s in media["streams"] if s.get("codec_type") == "audio"]
        video = [s for s in media["streams"] if s.get("codec_type") == "video" and not s.get("disposition", {}).get("attached_pic")]
        duration = float(media["format"]["duration"])
        supported = lambda codec: codec in ("aac", "alac", "mp3", "mp3float", "flac") or codec.startswith("pcm_")
        extension = Path(path).suffix.lower()[1:]
        containers = {"m4a": {"mov", "mp4", "m4a"}, "mp3": {"mp3"}, "wav": {"wav"},
                      "aif": {"aiff"}, "aiff": {"aiff"}, "aac": {"aac"}, "flac": {"flac"}, "caf": {"caf"}}
        if (not audio or video or any(not supported(s.get("codec_name", "")) for s in audio)
                or not (containers.get(extension, set()) & set(media["format"]["format_name"].split(",")))
                or not math.isfinite(duration) or not 0 < duration <= limits(config)[2]):
            raise ValueError()
        if expected_duration and duration < expected_duration - max(2.0, expected_duration * 0.02):
            raise ImportErrorSafe("SoundCloud returned a preview or incomplete track. It has not been imported or backed up.")
        return duration
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        if isinstance(error, ImportErrorSafe):
            raise
        raise ImportErrorSafe("The downloaded track could not be verified as playable audio.") from None


def download_audio(job, config, emit, downloader_factory=None, probe=verify_audio):
    maximum, reserve, duration_limit = limits(config)
    root = private_directory(config.get("soundCloudDownloadDirectory", str(Path.home() / "Music" / "Cue SoundCloud")))
    folder = private_directory(root / job["videoID"])
    if not folder.is_relative_to(root):
        raise ImportErrorSafe("The SoundCloud import folder is not available.")
    receipt = folder / ".cue-source.json"
    pending = folder / ".cue-pending.json"
    finals = [p for p in folder.glob(job["videoID"] + ".*") if p.suffix[1:] in AUDIO_EXTENSIONS]
    if len(finals) > 1:
        raise ImportErrorSafe("Several saved copies exist for this track. They have all been kept.")
    if finals:
        final = finals[0]
        if final.is_symlink() or not final.is_file():
            raise ImportErrorSafe("The existing download is not a regular audio file.")
        saved = catalog.read_json(receipt if receipt.exists() else pending) if receipt.exists() or pending.exists() else {}
        duration = probe(final, config, saved.get("expectedDuration", job.get("duration")))
        digest = catalog.digest_file(final)
        expected = saved.get("sha256") or job.get("_sha256")
        if expected and expected != digest:
            raise ImportErrorSafe("The saved track changed. Keep it safe and choose another download folder.")
        title = clean_title(saved.get("title", job["title"]), "SoundCloud track")
        track_id = saved.get("trackID", job.get("trackID"))
        private_json(receipt, {**saved, "title": title, "sha256": digest, "duration": duration})
        result = {"localPath": str(final), "duration": duration, "title": title, "_sha256": digest,
                  "provider": "soundcloud", "kind": "audio"}
        if track_id:
            result["trackID"] = track_id
        return result

    staging = private_directory(folder / ".staging")
    emit({"phase": "resolving", "progress": 0})
    if downloader_factory is None:
        try:
            from yt_dlp import YoutubeDL
            downloader_factory = YoutubeDL
        except ImportError:
            raise ImportErrorSafe("Install the Cue download helper's dependencies.") from None
    last_progress = [0.0]

    def check_space(required=0):
        if shutil.disk_usage(root).free < reserve + required:
            raise ImportErrorSafe("There is not enough free disk space. Free space, then retry.")

    def hook(event):
        if event.get("status") not in ("downloading", "finished"):
            return
        tick = time.monotonic()
        if event.get("status") != "finished" and tick - last_progress[0] < 0.3:
            return
        last_progress[0] = tick
        check_space()
        size = sum(p.stat().st_size for p in staging.iterdir() if p.is_file())
        if size > maximum * 2 or event.get("downloaded_bytes", 0) > maximum:
            raise ImportErrorSafe("This track exceeds the configured download size limit.")
        total = event.get("total_bytes") or event.get("total_bytes_estimate")
        progress = min(0.99, max(0, event.get("downloaded_bytes", 0) / total)) if total else 0
        emit({"phase": "downloading", "progress": progress})

    options = {"format": soundcloud_format, "outtmpl": str(staging / "source.%(ext)s"),
               "noplaylist": True, "playlistend": 1, "quiet": True, "no_warnings": True,
               "logger": QuietLogger(), "progress_hooks": [hook], "overwrites": False, "continuedl": True,
               "max_filesize": maximum, "socket_timeout": 30, "retries": 3, "fragment_retries": 3,
               "concurrent_fragment_downloads": 1, "cachedir": False, "writethumbnail": False,
               "writeinfojson": False, "usenetrc": False, "cookiefile": None, "cookiesfrombrowser": None,
               "skip_unavailable_fragments": False, "username": None, "password": None,
               "ffmpeg_location": config.get("ffmpegPath", "/opt/homebrew/bin/ffmpeg"),
               # HLS AAC may need a real M4A container; yt-dlp fixups stream-copy.
               "fixup": "detect_or_warn"}
    check_space()
    with downloader_factory(options) as downloader:
        info = downloader.extract_info(job["url"], download=False, ie_key="Soundcloud")
        if (not isinstance(info, dict) or info.get("entries") is not None or info.get("_type", "video") != "video"
                or not re.fullmatch(r"[0-9]{1,24}", str(info.get("id", "")))
                or info.get("availability") not in (None, "public") or info.get("is_live")):
            raise ImportErrorSafe("Choose one public SoundCloud track; playlists and restricted tracks are not supported.")
        soundcloud_url(info.get("webpage_url", job["url"]), allow_short=False)
        if soundcloud_preview(info) or "premium" in str(info.get("format_note", "")).lower():
            raise ImportErrorSafe("SoundCloud only returned a preview or restricted format. It has not been imported.")
        expected_duration = info.get("duration")
        if (type(expected_duration) not in (int, float) or not math.isfinite(expected_duration)
                or not 0 < expected_duration <= duration_limit):
            raise ImportErrorSafe("The track duration is unavailable or exceeds the import limit.")
        extension = info.get("ext")
        if extension not in AUDIO_EXTENSIONS or info.get("vcodec") != "none":
            raise ImportErrorSafe("SoundCloud did not provide a supported audio format.")
        estimate = info.get("filesize") or info.get("filesize_approx")
        if not estimate:
            bitrate = info.get("tbr") or info.get("abr")
            estimate = math.ceil(expected_duration * bitrate * 1000 / 8) if bitrate else maximum
        if estimate > maximum:
            raise ImportErrorSafe("This track exceeds the configured download size limit.")
        check_space(estimate * 2)  # Allow stream-copy container repair beside source.
        title, track_id = clean_title(info.get("title"), "SoundCloud track"), str(info["id"])
        metadata = {"provider": "soundcloud", "kind": "audio", "videoID": job["videoID"], "trackID": track_id,
                    "title": title, "fileExtension": extension, "expectedDuration": expected_duration}
        private_json(pending, metadata)
        emit({"phase": "downloading", "title": title, "trackID": track_id, "duration": expected_duration, "progress": 0})
        downloader.process_info(info)
    source = staging / ("source." + extension)
    if not source.is_file() or source.is_symlink() or not 0 < source.stat().st_size <= maximum:
        raise ImportErrorSafe("The downloader did not produce a complete audio file within the size limit.")
    duration = probe(source, config, expected_duration)
    digest = catalog.digest_file(source)
    with source.open("rb") as media:
        os.fsync(media.fileno())
    # Pin identity before promotion, including recovery between link and receipt.
    private_json(pending, {**metadata, "duration": duration, "sha256": digest})
    final = folder / (job["videoID"] + "." + extension)
    os.link(source, final)
    final.chmod(0o600)
    private_json(receipt, {**metadata, "duration": duration, "sha256": digest})
    source.unlink()
    sync_directory(staging)
    return {"localPath": str(final), "duration": duration, "title": title, "trackID": track_id,
            "provider": "soundcloud", "kind": "audio", "_sha256": digest}


def download_media(job, config, emit):
    return (download_audio if job.get("provider") == "soundcloud" else download_video)(job, config, emit)


def download_video(job, config, emit, downloader_factory=None, probe=verify_media):
    maximum, reserve, duration_limit = limits(config)
    root = private_directory(config["downloadDirectory"])
    folder = private_directory(root / job["videoID"])
    if not folder.is_relative_to(root):
        raise ImportErrorSafe("The import folder is not available.")
    final = folder / (job["videoID"] + ".mp4")
    receipt = folder / ".cue-source.json"
    # Recover a finalized master even if the helper stopped before recording its path.
    if final.exists():
        if final.is_symlink() or not final.is_file():
            raise ImportErrorSafe("The existing download is not a regular video file.")
        duration = probe(final, config)
        digest = catalog.digest_file(final)
        saved = catalog.read_json(receipt) if receipt.exists() else {}
        expected = saved.get("sha256") or job.get("_sha256")
        if expected and expected != digest:
            raise ImportErrorSafe("The saved video changed. Keep it safe and choose another download folder.")
        title = clean_title(saved.get("title", job["title"]), job["videoID"])
        private_json(receipt, {"videoID": job["videoID"], "title": title, "sha256": digest, "duration": duration})
        return {"localPath": str(final), "duration": duration, "title": title, "_sha256": digest}

    staging = private_directory(folder / ".staging")
    emit({"phase": "resolving", "progress": 0})
    if downloader_factory is None:
        try:
            from yt_dlp import YoutubeDL
            downloader_factory = YoutubeDL
        except ImportError:
            raise ImportErrorSafe("Install the Cue YouTube helper's downloader dependencies.") from None
    last_progress = [0.0]

    def check_space(required=0):
        if shutil.disk_usage(root).free < reserve + required:
            raise ImportErrorSafe("There is not enough free disk space. Free space, then retry.")

    def hook(event):
        if event.get("status") not in ("downloading", "finished"):
            return
        tick = time.monotonic()
        if event.get("status") != "finished" and tick - last_progress[0] < 0.3:
            return
        last_progress[0] = tick
        check_space()
        size = sum(p.stat().st_size for p in staging.iterdir() if p.is_file())
        if size > maximum * 2 or event.get("downloaded_bytes", 0) > maximum:
            raise ImportErrorSafe("This video exceeds the configured download size limit.")
        total = event.get("total_bytes") or event.get("total_bytes_estimate")
        progress = min(0.99, max(0, event.get("downloaded_bytes", 0) / total)) if total else 0
        emit({"phase": "downloading", "progress": progress})

    options = {"format": FORMAT, "outtmpl": str(staging / "source.%(ext)s"),
               "merge_output_format": "mp4", "noplaylist": True, "playlistend": 1,
               "quiet": True, "no_warnings": True, "logger": QuietLogger(),
               "progress_hooks": [hook], "overwrites": False, "continuedl": True,
               "max_filesize": maximum, "socket_timeout": 30, "retries": 3,
               "fragment_retries": 3, "concurrent_fragment_downloads": 1,
               "ffmpeg_location": config.get("ffmpegPath", "/opt/homebrew/bin/ffmpeg"),
               "cachedir": False, "fixup": "never", "writethumbnail": False,
               "writeinfojson": False, "usenetrc": False, "cookiefile": None,
               "cookiesfrombrowser": None, "skip_unavailable_fragments": False}
    if config.get("jsRuntimePath"):
        runtime_path = config["jsRuntimePath"]
        runtime = "deno" if Path(runtime_path).name.startswith("deno") else "node"
        options["js_runtimes"] = {runtime: {"path": runtime_path}}
    check_space()
    with downloader_factory(options) as downloader:
        info = downloader.extract_info(job["url"], download=False)
        if (not isinstance(info, dict) or info.get("id") != job["videoID"] or info.get("entries") is not None
                or info.get("is_live") or info.get("live_status") in ("is_live", "is_upcoming", "post_live")):
            raise ImportErrorSafe("Choose one finished YouTube video; live streams and playlists are not supported.")
        duration = info.get("duration")
        if type(duration) not in (int, float) or not math.isfinite(duration) or not 0 < duration <= duration_limit:
            raise ImportErrorSafe("The video duration is unavailable or exceeds the import limit.")
        formats = info.get("requested_formats") or [info]
        estimates = [f.get("filesize") or f.get("filesize_approx") or 0 for f in formats]
        estimate = sum(estimates) if all(estimates) else maximum
        if estimate > maximum:
            raise ImportErrorSafe("This video exceeds the configured download size limit.")
        check_space(estimate * 2)  # Keep space for source streams and stream-copy mux.
        title = clean_title(info.get("title"), job["videoID"])
        emit({"phase": "downloading", "title": title, "progress": 0})
        downloader.process_info(info)
    source = staging / "source.mp4"
    if not source.is_file() or source.is_symlink() or not 0 < source.stat().st_size <= maximum:
        raise ImportErrorSafe("The downloader did not produce a complete MP4 within the size limit.")
    duration = probe(source, config)
    digest = catalog.digest_file(source)
    with source.open("rb") as media:
        os.fsync(media.fileno())
    # Hard-link first rather than replacing: an existing master is never overwritten.
    os.link(source, final)
    final.chmod(0o600)
    private_json(receipt, {"videoID": job["videoID"], "title": title, "sha256": digest, "duration": duration})
    source.unlink()  # Only the second name for the now-finalized file is removed.
    sync_directory(staging)
    return {"localPath": str(final), "duration": duration, "title": title, "_sha256": digest}


def backup_video(job, config, store_factory=None):
    provider = job.get("provider", "youtube")
    kind = "audio" if provider == "soundcloud" else "video"
    label = "Track" if kind == "audio" else "Video"
    if not backup_configured(config):
        raise ImportErrorSafe(label + " saved on this Mac. Configure Cue server backup, then retry.")
    backup_config = catalog.read_json(config["backupConfig"])
    spec = backup_config["backup"]
    load_credentials(config["backupEnvFile"], {spec["accessKeyEnv"], spec["secretKeyEnv"]})
    state = private_directory(Path(config["stateDirectory"]) / "backups" / job["id"])
    selection = state / "selection.json"
    stable_id = provider + "-" + (job.get("trackID") or job["videoID"])
    private_json(selection, {"items": [{"id": stable_id, "kind": kind,
                                       "title": job["title"], "path": job["localPath"]}]})
    upload_state = Path(config.get("backupStateDirectory", str(state / "uploads")))
    # Share receipts and the publisher lock with other Cue backup jobs when set.
    # publisher_lock fails promptly if busy; a retry retains the finished master.
    try:
        with catalog.publisher_lock(upload_state):
            plan = catalog.build_backup_plan(selection)
            if plan["objects"][0]["sha256"] != job.get("_sha256"):
                raise ImportErrorSafe("The saved " + ("track" if kind == "audio" else "video") + " changed before backup. The local file has been kept.")
            stores = (store_factory or catalog.stores_from_config)(backup_config, upload_state, roles=("backup",))
            # catalog progress is not forwarded to the app or helper logs.
            with open(os.devnull, "w") as sink, contextlib.redirect_stdout(sink):
                version = catalog.backup_originals(plan, stores[0])
    except catalog.CatalogError as error:
        if str(error) == "Another publisher is using this state directory":
            raise ImportErrorSafe(label + " saved on this Mac. Cue backup is busy; retry when it finishes.") from None
        raise
    private_json(state / "receipt.json", {"version": version, "videoID": job["videoID"], "provider": provider, "kind": kind,
                                          "sha256": plan["objects"][0]["sha256"], "verifiedAt": now()})
    return version


def run_job(job, config, emit, download=download_media, backup=backup_video):
    try:
        if job.get("kind") == "playlist":
            expand_playlist(job, config, emit)
            return
        local = download(job, config, emit)
        job = {**job, **local}
        # Persist/present local readiness before the first private cloud operation.
        emit({**local, "phase": "downloaded", "progress": 1})
        if not (config.get("backupConfig") or config.get("backupEnvFile")):
            emit({"phase": "savedLocally", "progress": 1})
            return
        emit({"phase": "backingUp", "progress": 0})
        version = backup(job, config)
        emit({"phase": "complete", "progress": 1, "backupVersion": version})
    except ImportErrorSafe as error:
        emit({"phase": "failed", "error": str(error)})
    except Exception as error:
        label = "Track" if job.get("provider") == "soundcloud" else "Video"
        source = "SoundCloud" if job.get("provider") == "soundcloud" else "YouTube"
        phase_error = (label + " saved on this Mac. Cue server backup failed; retry to back up the same file."
                       if job.get("localPath") else
                       source + " download failed. Check the URL and connection, or update the Cue downloader.")
        if (type(error).__name__ == "DownloadError" and not job.get("localPath")
                and re.search(r"\bThis video is DRM protected\b", str(error), re.IGNORECASE)):
            # Classify this known extractor failure without forwarding its URLs,
            # track identifiers, tokens or diagnostic text to the app.
            phase_error = "This item is protected and cannot be downloaded."
        emit({"phase": "failed", "error": phase_error})


def run_worker(job, config, emit, runner=run_job):
    """Lifetime lock survives loss of the supervisor and prevents duplicate writers."""
    directory = private_directory(Path(config["stateDirectory"]) / "workers")
    with open(directory / (job["id"] + ".lock"), "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            emit({"phase": "failed", "error": "This import is still running in an earlier helper. Retry when it finishes."})
            return
        runner(job, config, emit)


class JobQueue:
    def __init__(self, config):
        self.config = config
        self.state = private_directory(config["stateDirectory"])
        private_directory(config["downloadDirectory"])
        limits(config)
        self.lock = threading.RLock()
        self.wake = threading.Event()
        self.stopping = threading.Event()
        self.process = None
        self.active_id = None
        self.thread = None
        path = self.state / "jobs.json"
        self.jobs = catalog.read_json(path).get("jobs", []) if path.exists() else []
        for job in self.jobs:
            if job["phase"] in ACTIVE:
                job.update(phase="downloading" if job.get("kind") == "playlist" and job.get("_expanded") else "queued", updatedAt=now())
        self.refresh_parents()
        self.save()
        token_path = self.state / "token.json"
        self.token = catalog.read_json(token_path)["token"] if token_path.exists() else secrets.token_urlsafe(32)
        private_json(token_path, {"token": self.token})

    def save(self):
        private_json(self.state / "jobs.json", {"jobs": self.jobs})

    def public(self, job):
        result = {k: v for k, v in job.items() if k in PUBLIC_FIELDS}
        result.setdefault("provider", "youtube")
        result.setdefault("kind", "video")
        result.setdefault("independentlyRequested", True)
        result.setdefault("parentIDs", [])
        return result

    def snapshot(self):
        with self.lock:
            return {"jobs": [self.public(j) for j in self.jobs], "backupConfigured": backup_configured(self.config)}

    def add(self, url):
        url, video_id, provider, kind = normalize_import_url(url)
        with self.lock:
            existing = next((j for j in self.jobs if j["videoID"] == video_id and j.get("provider", "youtube") == provider
                             and j.get("kind", "video") == kind), None)
            if existing:
                changed = False
                if not existing.get("independentlyRequested", True):
                    existing.update(independentlyRequested=True, updatedAt=now())
                    changed = True
                if kind == "playlist" and existing["phase"] not in ACTIVE:
                    self.retry_job(existing)
                    existing["_expanded"] = False
                    changed = True
                    self.wake.set()
                if changed:
                    self.save()
                return self.public(existing), False
            if len(self.jobs) >= 1000:
                raise ImportErrorSafe("The import history is full.")
            job = {"id": str(uuid.uuid4()), "url": url, "videoID": video_id,
                   "title": url.rsplit("/", 1)[-1] if provider == "soundcloud" else video_id,
                   "provider": provider, "kind": kind,
                   "phase": "queued", "createdAt": now(), "updatedAt": now(), "_attempt": 0,
                   "independentlyRequested": True, "parentIDs": []}
            if kind == "playlist":
                job.update(childIDs=[], totalCount=0, localCount=0, completedCount=0, failedCount=0, unavailableCount=0, _expanded=False)
            self.jobs.append(job)
            self.save()
            self.wake.set()
            return self.public(job), True

    def mutate(self, identifier, action):
        with self.lock:
            job = next((j for j in self.jobs if j["id"] == identifier), None)
            if not job:
                raise KeyError(identifier)
            if action == "cancel" and job["phase"] in ACTIVE:
                job.update(phase="cancelled", updatedAt=now())
                stop_ids = {identifier}
                if job.get("kind") == "playlist":
                    by_id = {j["id"]: j for j in self.jobs}
                    for child_id in set(job.get("childIDs", [])):
                        child = by_id.get(child_id)
                        if not child or child.get("independentlyRequested", True) or child["phase"] not in ACTIVE:
                            continue
                        other_parents = [by_id.get(p) for p in child.get("parentIDs", []) if p != identifier]
                        if any(p and p["phase"] in ACTIVE for p in other_parents):
                            continue
                        child.update(phase="cancelled", updatedAt=now())
                        stop_ids.add(child_id)
                self.refresh_parents()
                self.save()
                if self.active_id in stop_ids and self.process:
                    stop_process(self.process)
            elif action == "retry" and (job["phase"] in ("failed", "cancelled", "partial")
                                        or (job["phase"] == "savedLocally" and backup_configured(self.config))):
                self.retry_job(job)
                if job.get("kind") == "playlist":
                    if job.get("unavailableCount", 0) or not job.get("_expanded"):
                        # Membership may have changed. Do not start prior failed
                        # entries until the replacement listing commits atomically.
                        job["_expanded"] = False
                    else:
                        retry_phases = {"failed", "cancelled"}
                        if backup_configured(self.config):
                            retry_phases.add("savedLocally")
                        for child in self.jobs:
                            if child["id"] in job.get("childIDs", []) and child["phase"] in retry_phases:
                                self.retry_job(child)
                        job["phase"] = "downloading"
                self.refresh_parents()
                self.save()
                self.wake.set()
            return self.public(job)

    def retry_job(self, job):
        job.pop("error", None)
        job.update(phase="queued", updatedAt=now(), _attempt=job.get("_attempt", 0) + 1)

    def refresh_parents(self, jobs=None):
        jobs = self.jobs if jobs is None else jobs
        by_id = {j["id"]: j for j in jobs}
        for parent in jobs:
            if parent.get("kind") != "playlist" or not parent.get("_expanded"):
                continue
            children = [by_id.get(i) for i in parent.get("childIDs", [])]
            completed = sum(c is not None and c["phase"] == "complete" for c in children)
            local = sum(c is not None and bool(c.get("localPath")) for c in children)
            locally_finished = sum(c is not None and c["phase"] == "savedLocally" for c in children)
            failed = sum(c is None or c["phase"] in ("failed", "cancelled") for c in children)
            unavailable = parent.get("unavailableCount", 0)
            total = len(children) + unavailable
            previous = (parent.get("localCount"), parent.get("completedCount"), parent.get("failedCount"), parent["phase"])
            parent.update(totalCount=total, localCount=local, completedCount=completed, failedCount=failed,
                          progress=(completed + locally_finished) / total if total else 0)
            if parent["phase"] != "cancelled":
                if any(c is not None and c["phase"] in ACTIVE for c in children):
                    parent["phase"] = "downloading"
                elif total and completed == total:
                    parent["phase"] = "complete"
                    parent.pop("error", None)
                elif total and completed + locally_finished == total:
                    parent["phase"] = "savedLocally"
                    parent.pop("error", None)
                else:
                    parent["phase"] = "partial" if total else "failed"
                    parent["error"] = f"{local} saved locally, {completed} backed up, {failed} failed or cancelled, {unavailable} unavailable. Retry to continue."
            if previous != (local, completed, failed, parent["phase"]):
                parent["updatedAt"] = now()

    def commit_expansion(self, parent, event):
        entries = event.get("_playlistEntries")
        if not isinstance(entries, list) or not entries or len(entries) > MAX_PLAYLIST:
            raise ImportErrorSafe("Playlist expansion must contain 1 to 500 items.")
        provider = parent.get("provider", "youtube")
        normalized = [normalize_playlist_entry(entry, provider) for entry in entries]
        staged = copy.deepcopy(self.jobs)
        by_id = {j["id"]: j for j in staged}
        group = by_id[parent["id"]]
        # Remove prior group membership on an explicit re-expansion only.
        for child in staged:
            if parent["id"] in child.get("parentIDs", []):
                child["parentIDs"].remove(parent["id"])
        group.update(childIDs=[], unavailableCount=sum(e is None for e in normalized), _expanded=True,
                     phase="downloading", title=clean_title(event.get("title"), parent["title"]), updatedAt=now())
        group.pop("error", None)
        for entry in normalized:
            if entry is None:
                continue
            child = next((j for j in staged if j.get("kind", "video") == entry["kind"]
                          and j.get("provider", "youtube") == provider
                          and (j["videoID"] == entry["videoID"] or
                               (provider == "soundcloud" and entry.get("trackID") and j.get("trackID") == entry["trackID"]))), None)
            if child is None:
                child = {**entry, "id": str(uuid.uuid4()), "phase": "queued", "createdAt": now(), "updatedAt": now(),
                         "_attempt": 0, "independentlyRequested": False, "parentIDs": []}
                staged.append(child)
            elif child["phase"] in ("failed", "cancelled", "complete", "savedLocally"):
                # A new explicit playlist request re-verifies saved bytes and
                # private receipts in the worker; it never trusts a stale path.
                self.retry_job(child)
            if parent["id"] not in child.setdefault("parentIDs", []):
                child["parentIDs"].append(parent["id"])
            group["childIDs"].append(child["id"])
        if len(staged) > 1000:
            raise ImportErrorSafe("There is not enough room in the 1,000-item import history for this playlist.")
        by_id = {j["id"]: j for j in staged}
        for child in staged:
            if (child.get("kind") != "playlist" and child["phase"] == "queued"
                    and not child.get("independentlyRequested", True)
                    and not any(by_id.get(p, {}).get("phase") in ACTIVE for p in child.get("parentIDs", []))):
                child.update(phase="cancelled", updatedAt=now())
        self.refresh_parents(staged)
        # One atomic state file transaction; failure leaves the live queue untouched.
        private_json(self.state / "jobs.json", {"jobs": staged})
        old = {j["id"]: j for j in self.jobs}
        self.jobs = []
        for item in staged:
            if item["id"] in old:
                original = old[item["id"]]
                original.clear()
                original.update(item)
                self.jobs.append(original)
            else:
                self.jobs.append(item)
        self.wake.set()

    def next_job(self):
        # Resolve queued groups first so their shared items are known, then keep
        # each group's source order while using one worker for every media file.
        for job in self.jobs:
            if job["phase"] == "queued" and job.get("kind") == "playlist" and not job.get("_expanded"):
                return job
        by_id = {j["id"]: j for j in self.jobs}
        for parent in self.jobs:
            if parent.get("kind") == "playlist" and parent["phase"] in ACTIVE and parent.get("_expanded"):
                for child_id in parent.get("childIDs", []):
                    if child_id in by_id and by_id[child_id]["phase"] == "queued":
                        return by_id[child_id]
        return next((j for j in self.jobs if j["phase"] == "queued" and j.get("kind") != "playlist"), None)

    def start(self):
        self.thread = threading.Thread(target=self.work, daemon=True)
        self.thread.start()

    def stop(self):
        self.stopping.set()
        self.wake.set()
        with self.lock:
            if self.process:
                stop_process(self.process)
        if self.thread:
            self.thread.join(timeout=10)

    def apply_event(self, job, event, attempt=None):
        with self.lock:
            if (job["phase"] == "cancelled" or self.stopping.is_set()
                    or (attempt is not None and attempt != job.get("_attempt", 0))):
                return
            if job.get("kind") == "playlist" and "_playlistEntries" in event:
                try:
                    self.commit_expansion(job, event)
                except ImportErrorSafe as error:
                    job.update(phase="failed", error=str(error), updatedAt=now())
                    self.save()
                return
            for key, value in event.items():
                if key in {"title", "phase", "progress", "localPath", "duration", "error", "backupVersion", "trackID", "_sha256"}:
                    job[key] = value
            job["updatedAt"] = now()
            self.refresh_parents()
            self.save()

    def work(self):
        while not self.stopping.is_set():
            with self.lock:
                job = self.next_job()
                if job:
                    job.update(phase="resolving", updatedAt=now())
                    self.save()
                    self.active_id = job["id"]
                    attempt = job.get("_attempt", 0)
                    # Do not give the worker the API token or the connection-file path.
                    worker_config = {k: v for k, v in self.config.items() if k != "connectionFile"}
                    command = [self.config.get("pythonPath", sys.executable), str(Path(__file__).resolve()), "--worker"]
                    try:
                        self.process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                                        stderr=subprocess.DEVNULL, text=True, start_new_session=True,
                                                        env=worker_environment())
                        process = self.process
                        process.stdin.write(json.dumps({"job": dict(job), "config": worker_config}) + "\n")
                        process.stdin.close()
                    except OSError:
                        if self.process:
                            stop_process(self.process)
                        self.process, self.active_id = None, None
                        job.update(phase="failed", updatedAt=now(), error="The download helper could not start. Reinstall the Cue YouTube helper.")
                        self.refresh_parents()
                        self.save()
                        continue
            if not job:
                self.wake.wait(1)
                self.wake.clear()
                continue
            try:
                for line in process.stdout:
                    try:
                        event = json.loads(line)
                        if isinstance(event, dict):
                            self.apply_event(job, event, attempt)
                    except (ValueError, TypeError):
                        continue
                process.wait()
            finally:
                process.stdout.close()
                with self.lock:
                    self.process, self.active_id = None, None
                    if (job["phase"] in ACTIVE and job.get("_attempt", 0) == attempt
                            and not (job.get("kind") == "playlist" and job.get("_expanded"))):
                        job.update(phase="queued" if self.stopping.is_set() else "failed", updatedAt=now())
                        if not self.stopping.is_set():
                            job["error"] = "The import helper stopped. Retry to continue from saved files."
                        self.refresh_parents()
                        self.save()


def stop_process(process):
    try:
        os.killpg(process.pid, signal.SIGTERM)
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait(timeout=3)
    except ProcessLookupError:
        pass


def worker_environment():
    # Source extraction and ffmpeg never inherit cloud credentials or account tokens.
    allowed = {"HOME", "PATH", "TMPDIR", "LANG", "LC_ALL", "SSL_CERT_FILE", "SSL_CERT_DIR", "AWS_CA_BUNDLE"}
    return {k: v for k, v in os.environ.items() if k in allowed}


def make_server(queue):
    class Handler(BaseHTTPRequestHandler):
        server_version = "CueYouTube"

        def log_message(self, *args):
            pass

        def respond(self, code, payload):
            body = catalog.canonical(payload)
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(body)

        def authorized(self):
            host = self.headers.get("Host", "")
            expected_host = "127.0.0.1:" + str(self.server.server_port)
            if (host != expected_host or "Origin" in self.headers or "Sec-Fetch-Site" in self.headers
                    or "Referer" in self.headers or self.client_address[0] != "127.0.0.1"):
                self.respond(403, {"error": "Only the local Cue app may use this helper."})
                return False
            expected = "Bearer " + queue.token
            if not secrets.compare_digest(self.headers.get("Authorization", "").encode("utf-8"), expected.encode("ascii")):
                self.respond(401, {"error": "Cue helper authentication failed."})
                return False
            return True

        def do_GET(self):
            if self.authorized():
                if self.path == "/v1/jobs":
                    self.respond(200, queue.snapshot())
                else:
                    self.respond(404, {"error": "Not found."})

        def do_POST(self):
            if not self.authorized():
                return
            try:
                if self.headers.get("Transfer-Encoding") or self.headers.get_content_type() != "application/json":
                    self.respond(400, {"error": "Send a JSON request."})
                    return
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 <= length <= MAX_REQUEST:
                    self.respond(413, {"error": "Request is too large."})
                    return
                self.connection.settimeout(5)
                body = json.loads(self.rfile.read(length) or b"{}")
                if not isinstance(body, dict):
                    raise ValueError()
                if self.path == "/v1/jobs":
                    job, added = queue.add(body.get("url"))
                    self.respond(202 if added else 200, {"job": job})
                    return
                match = re.fullmatch(r"/v1/jobs/([a-f0-9-]{36})/(retry|cancel)", self.path)
                if match:
                    self.respond(200, {"job": queue.mutate(*match.groups())})
                else:
                    self.respond(404, {"error": "Not found."})
            except ImportErrorSafe as error:
                self.respond(400, {"error": str(error)})
            except KeyError:
                self.respond(404, {"error": "Import not found."})
            except (ValueError, OSError):
                self.respond(400, {"error": "Invalid JSON request."})

        def do_OPTIONS(self):
            if self.authorized():
                self.respond(405, {"error": "Method not supported."})

    return ThreadingHTTPServer(("127.0.0.1", 0), Handler)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config")
    parser.add_argument("--worker", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    os.umask(0o077)
    if args.worker:
        payload = json.loads(sys.stdin.readline())
        run_worker(payload["job"], payload["config"], lambda event: print(json.dumps(event), flush=True))
        return
    if not args.config:
        parser.error("--config is required")
    config = catalog.read_json(args.config)
    state = private_directory(config["stateDirectory"])
    with open(state / "helper.lock", "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("Cue YouTube helper is already running.") from None
        queue = JobQueue(config)
        server = make_server(queue)
        connection = Path(config["connectionFile"])
        private_directory(connection.parent)
        private_json(connection, {"port": server.server_port, "token": queue.token})
        queue.start()

        def shutdown(signum, frame):
            threading.Thread(target=server.shutdown, daemon=True).start()

        signal.signal(signal.SIGTERM, shutdown)
        signal.signal(signal.SIGINT, shutdown)
        try:
            server.serve_forever(poll_interval=0.25)
        finally:
            queue.stop()
            server.server_close()


if __name__ == "__main__":
    main()
