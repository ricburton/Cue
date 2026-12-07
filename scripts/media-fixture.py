#!/usr/bin/env python3
"""Generate visibly synthetic silent AV fixtures, never copy a user's library."""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "infrastructure" / "media"))
from catalog import atomic_json, build_plan

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--output", default="build/cue-media/fixture")
parser.add_argument("--port", type=int, default=8765)
args = parser.parse_args()
output = Path(args.output).resolve()
sources = output / "sources"
sources.mkdir(parents=True, exist_ok=True)
video, audio = sources / "test-video.mp4", sources / "test-audio.m4a"
for path in (video, audio):
    if path.exists():
        parser.error("Choose an empty output directory; existing files are never replaced")
subprocess.run(["ffmpeg", "-v", "error", "-n", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24",
    "-t", "12", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-movflags", "+faststart", str(video)], check=True)
subprocess.run(["ffmpeg", "-v", "error", "-n", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo",
    "-t", "18", "-c:a", "aac", "-movflags", "+faststart", str(audio)], check=True)
selection = {"items": [
    {"id": "cue-fixture-video", "title": "Synthetic video test", "kind": "video", "path": str(video)},
    {"id": "cue-fixture-audio", "title": "Synthetic silent audio test", "kind": "audio", "path": str(audio)}]}
selection_path = output / "selection.json"
atomic_json(selection_path, selection)
plan = build_plan(selection_path, f"http://127.0.0.1:{args.port}", allow_local=True)
for obj in plan["objects"]:
    target = output / obj["key"]
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(obj["path"], target)
atomic_json(output / "catalog.json", plan["manifest"])
atomic_json(output / "plan.json", plan)
print("Synthetic fixture ready:", output)
print(f"python3 scripts/media-serve.py {output} --port {args.port}")
