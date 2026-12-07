#!/usr/bin/env python3
"""Serve an explicitly selected local fixture directory over loopback HTTP."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "infrastructure" / "media"))
from range_server import main

if __name__ == "__main__":
    main()
