#!/usr/bin/env python3
"""Wrapper script for Grok Bot return-path CLI (run over SSH on the host)."""

import sys
from pathlib import Path

SRC = Path(__file__).resolve().parent.parent / "src"
if str(SRC) not in sys.path:
    sys.path.insert(0, str(SRC))

from grokbot_session_provider.cli import main  # noqa: E402

if __name__ == "__main__":
    sys.exit(main())
