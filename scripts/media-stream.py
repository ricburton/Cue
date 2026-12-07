#!/usr/bin/env python3
"""Ingest verified original backups and prepare Cloudflare Stream MP4 delivery."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "infrastructure" / "media"))
from stream import main

if __name__ == "__main__":
    main()
