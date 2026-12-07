#!/usr/bin/env python3
"""Run provider-independent catalog, upload/recovery and HTTP range checks."""
import sys
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "infrastructure" / "media"
sys.path.insert(0, str(root))
suite = unittest.defaultTestLoader.discover(str(root / "tests"))
sys.exit(not unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful())
