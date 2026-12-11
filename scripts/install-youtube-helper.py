#!/usr/bin/env python3
"""Install Cue's current-user download helper; never touch other backup services."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile


LABEL = "com.cue.youtube-import"
SOURCE_FILES = ("youtube_import.py", "catalog.py", "incremental.py", "requirements.txt")


class InstallError(ValueError):
    pass


def private_directory(path: Path) -> Path:
    """Only tighten permissions on the directory belonging to this helper."""
    if path.is_symlink():
        raise InstallError("Helper directories must not be symbolic links")
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = path.stat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid():
        raise InstallError("Helper directories must belong to the current user")
    path.chmod(0o700)
    return path


def existing_file(value: str, *, secret: bool = False) -> Path:
    path = Path(value).expanduser().absolute()
    try:
        info = path.lstat()
    except OSError:
        raise InstallError("A supplied backup configuration file does not exist") from None
    if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid():
        raise InstallError("Backup files must be regular files owned by the current user; no symlinks")
    if secret and stat.S_IMODE(info.st_mode) & 0o077:
        raise InstallError("The backup credential file must have owner-only permissions (chmod 600)")
    return path


def atomic_private_file(path: Path, data: bytes) -> None:
    if path.is_symlink():
        raise InstallError("Refusing to replace a symbolic link in the helper installation")
    fd, temporary = tempfile.mkstemp(prefix=".cue-install-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as output:
            output.write(data)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def executable(value: str) -> Path:
    found = shutil.which(value)
    if not found:
        raise InstallError("Required executable is unavailable: " + value)
    return Path(found).absolute()


def command(arguments: list[str], label: str, *, capture: bool = False) -> str:
    # No shell expansion and no credentials in arguments or captured diagnostics.
    result = subprocess.run(arguments, check=False, text=True, capture_output=True)
    if result.returncode:
        raise InstallError(label + " failed; the helper was not successfully installed")
    return result.stdout.strip() if capture else ""


def javascript_runtime() -> Path:
    for name, minimum in (("deno", (2, 3, 0)), ("node", (22, 0, 0))):
        candidates = (shutil.which(name), "/opt/homebrew/bin/" + name, "/usr/local/bin/" + name)
        for candidate in dict.fromkeys(path for path in candidates if path):
            path = Path(candidate)
            if not path.is_file() or not os.access(path, os.X_OK):
                continue
            result = subprocess.run([str(path), "--version"], capture_output=True, text=True, check=False)
            version = re.search(r"(?:^|\s)v?(\d+)\.(\d+)\.(\d+)", result.stdout)
            if result.returncode == 0 and version and tuple(map(int, version.groups())) >= minimum:
                return path.absolute()
    raise InstallError("Install Deno 2.3+ or Node 22+ before installing the Cue download helper")


def make_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bundle-id", required=True, help="Exact installed Cue Mac CFBundleIdentifier")
    parser.add_argument("--backup-config", help="Existing Cue private backup provider config; no embedded credentials")
    parser.add_argument("--backup-env", help="Existing owner-only file containing the configured CUE_ credentials")
    parser.add_argument("--backup-state", help="Existing private Store receipts directory, sharing its publisher lock")
    parser.add_argument("--python", default=sys.executable, help="Python 3.10+ used for the dedicated virtual environment")
    parser.add_argument("--install-no-start", action="store_true", help="Install files but leave this helper stopped")
    return parser


def install(args: argparse.Namespace) -> None:
    if sys.platform != "darwin" or os.getuid() == 0:
        raise InstallError("Run this installer as the signed-in Mac user, without sudo")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9-]*(?:\.[A-Za-z0-9][A-Za-z0-9-]*)+", args.bundle_id):
        raise InstallError("bundle-id must be the app's reverse-DNS identifier")
    home = Path.home()
    helper = private_directory(home / "Library" / "Application Support" / "Cue YouTube")
    configuration = helper / "config.json"
    if configuration.exists() and not any((args.backup_config, args.backup_env, args.backup_state)):
        try:
            previous = json.loads(existing_file(str(configuration), secret=True).read_text())
            args.backup_config = previous.get("backupConfig")
            args.backup_env = previous.get("backupEnvFile")
            args.backup_state = previous.get("backupStateDirectory")
        except (ValueError, AttributeError, OSError):
            raise InstallError("Existing helper configuration is unreadable; it has been left in place") from None
    if bool(args.backup_config) != bool(args.backup_env):
        raise InstallError("Supply both --backup-config and --backup-env, or neither")
    if args.backup_state and not args.backup_config:
        raise InstallError("--backup-state requires --backup-config and --backup-env")

    config_path = existing_file(args.backup_config) if args.backup_config else None
    env_path = existing_file(args.backup_env, secret=True) if args.backup_env else None
    if config_path:
        try:
            provider = json.loads(config_path.read_text())
            spec = provider["backup"]
            if not isinstance(spec, dict) or not all(
                re.fullmatch(r"CUE_[A-Z0-9_]+", spec.get(key, ""))
                for key in ("accessKeyEnv", "secretKeyEnv")
            ):
                raise ValueError()
        except (ValueError, KeyError, TypeError, OSError):
            raise InstallError("Backup configuration must contain the private backup store and CUE_ credential variable names") from None

    backup_state = Path(args.backup_state).expanduser().absolute() if args.backup_state else None
    if backup_state and (backup_state.is_symlink() or not backup_state.is_dir()
                         or backup_state.stat().st_uid != os.getuid()):
        raise InstallError("--backup-state must be an existing current-owner directory, not a symlink")

    source = Path(__file__).resolve().parents[1] / "infrastructure" / "media"
    if any(not (source / name).is_file() for name in SOURCE_FILES):
        raise InstallError("Run this installer from a complete Cue checkout containing youtube_import.py")
    python = executable(args.python)
    command([str(python), "-c", "import sys; sys.exit(sys.version_info < (3, 10))"], "Python version check")
    ffmpeg = executable(shutil.which("ffmpeg") or
                        next((path for path in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg")
                              if os.access(path, os.X_OK)), "ffmpeg"))
    ffprobe = ffmpeg.with_name("ffprobe")
    if not ffprobe.is_file() or not os.access(ffprobe, os.X_OK):
        raise InstallError("ffprobe must be installed alongside ffmpeg")
    javascript = javascript_runtime()

    code = private_directory(helper / "code")
    logs = private_directory(helper / "logs")
    state = private_directory(helper / "state")
    downloads = private_directory(home / "Movies" / "Cue YouTube")
    soundcloud_downloads = private_directory(home / "Music" / "Cue SoundCloud")
    connection_dir = private_directory(home / "Library" / "Containers" / args.bundle_id
                                       / "Data" / "Library" / "Application Support" / "CueYouTube")
    launch_agents = home / "Library" / "LaunchAgents"
    launch_agents.mkdir(mode=0o700, parents=True, exist_ok=True)
    if launch_agents.is_symlink() or launch_agents.stat().st_uid != os.getuid():
        raise InstallError("LaunchAgents must be a directory owned by the current user")
    plist_path = launch_agents / (LABEL + ".plist")
    service = "gui/" + str(os.getuid()) + "/" + LABEL

    # Stop only this exact helper before changing its interpreter or code.
    loaded = subprocess.run(["/bin/launchctl", "print", service], capture_output=True, check=False)
    if loaded.returncode == 0:
        command(["/bin/launchctl", "bootout", service], "Stopping the existing Cue download helper")

    environment = helper / ".venv"
    if environment.is_symlink():
        raise InstallError("The helper virtual environment must not be a symbolic link")
    print("Preparing the private Python environment…", flush=True)
    command([str(python), "-m", "venv", str(environment)], "Virtual environment creation")
    environment.chmod(0o700)
    venv_python = environment / "bin" / "python"
    # requirements.txt pins the existing backup SDK. yt-dlp tracks current site changes.
    print("Installing yt-dlp and the Cue backup dependencies…", flush=True)
    command([str(venv_python), "-m", "pip", "install", "--disable-pip-version-check", "--upgrade",
             "-r", str(source / "requirements.txt"), "yt-dlp[default]", "certifi"], "Dependency installation")
    certificate_bundle = command(
        [str(venv_python), "-c", "import boto3, certifi, yt_dlp, yt_dlp_ejs; print(certifi.where())"],
        "Dependency import check", capture=True)
    versions = command(
        [str(venv_python), "-c", "import importlib.metadata as m, json; print(json.dumps({name: m.version(name) for name in ('yt-dlp', 'yt-dlp-ejs', 'boto3', 'botocore', 's3transfer', 'certifi')}))"],
        "Dependency version check", capture=True)
    atomic_private_file(helper / "dependency-versions.json", versions.encode() + b"\n")
    for name in SOURCE_FILES:
        atomic_private_file(code / name, (source / name).read_bytes())

    config = {"stateDirectory": str(state), "downloadDirectory": str(downloads),
              "soundCloudDownloadDirectory": str(soundcloud_downloads),
              "connectionFile": str(connection_dir / "connection.json"),
              "ffmpegPath": str(ffmpeg), "jsRuntimePath": str(javascript)}
    if config_path:
        config.update(backupConfig=str(config_path), backupEnvFile=str(env_path))
    if backup_state:
        config["backupStateDirectory"] = str(backup_state)
    atomic_private_file(configuration, json.dumps(config, indent=2).encode() + b"\n")

    search_path = list(dict.fromkeys([str(environment / "bin"), str(ffmpeg.parent), str(javascript.parent),
                                    "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]))
    agent = {"Label": LABEL,
             "ProgramArguments": [str(venv_python), str(code / "youtube_import.py"), "--config", str(configuration)],
             "WorkingDirectory": str(helper), "RunAtLoad": True, "KeepAlive": True,
             "ThrottleInterval": 10, "ProcessType": "Standard", "Umask": 0o077,
             "EnvironmentVariables": {"PATH": ":".join(search_path), "PYTHONUNBUFFERED": "1",
                                      "SSL_CERT_FILE": certificate_bundle, "AWS_CA_BUNDLE": certificate_bundle},
             "StandardOutPath": str(logs / "helper.log"), "StandardErrorPath": str(logs / "helper-error.log")}
    atomic_private_file(plist_path, plistlib.dumps(agent))
    print("Installed helper: " + str(helper))
    print("Saved videos: " + str(downloads))
    print("Saved SoundCloud audio: " + str(soundcloud_downloads))
    if args.install_no_start:
        print("Helper is stopped; start it with launchctl bootstrap gui/$(id -u) followed by the LaunchAgent path.")
        return
    command(["/bin/launchctl", "bootstrap", "gui/" + str(os.getuid()), str(plist_path)], "LaunchAgent bootstrap")
    command(["/bin/launchctl", "kickstart", service], "LaunchAgent start")
    print("Cue download helper start requested. Open Download from Link… in Cue to check the connection.")
    if not config_path:
        print("Private backup is not configured. Reinstall with --backup-config and --backup-env to enable it.")


def main() -> int:
    parser = make_parser()
    args = parser.parse_args()
    previous_umask = os.umask(0o077)
    try:
        install(args)
        return 0
    except (InstallError, OSError) as error:
        message = str(error) if isinstance(error, InstallError) else "A filesystem or process operation failed"
        print("Cue download helper setup: " + message, file=sys.stderr)
        return 1
    finally:
        os.umask(previous_umask)


if __name__ == "__main__":
    raise SystemExit(main())
