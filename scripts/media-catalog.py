#!/usr/bin/env python3
"""Publish Cue's public catalog. See docs/media-hosting.md."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "infrastructure" / "media"))
from catalog import main

if __name__ == "__main__":
    main()
