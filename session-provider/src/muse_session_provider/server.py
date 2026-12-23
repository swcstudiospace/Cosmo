"""Shipped server entry point (`python3 -m muse_session_provider.server`).

The extracted package historically relied on an unshipped legacy
bridge.py launcher; this module is that launcher's shipped
replacement surface: it binds no plane/flow of its own (those stay
host-side) and fails closed with a clear message when no host
launcher (KBRIDGE_LAUNCHER) is bound, instead of the systemd unit
pointing at a missing file.
"""
import os
import sys
from pathlib import Path


def main():
    launcher = os.environ.get("KBRIDGE_LAUNCHER", "").strip()
    if launcher and Path(launcher).exists():
        # F-49: forward our own argv — discarding it silently dropped
        # every flag the service manager/installer passed through.
        os.execv(sys.executable,
                 [sys.executable, launcher] + sys.argv[1:])
    print("muse_session_provider.server: no host launcher bound "
          "(set KBRIDGE_LAUNCHER to the host bridge launcher); "
          "refusing to serve without plane/flow adapters",
          file=sys.stderr)
    return 78


if __name__ == "__main__":
    sys.exit(main())
