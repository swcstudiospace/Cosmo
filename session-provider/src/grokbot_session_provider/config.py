"""Configuration and mode-0600 secret loading for Grok Bot Session Provider.

Secrets and webhook URLs are read from mode-0600 files (or env vars) at
call time and are never logged, printed, or echoed in error details.
"""

from __future__ import annotations

import ipaddress
import os
import stat
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlparse

DEFAULT_RUN_DIR = Path.home() / ".omega-host" / "grokbot-provider"
DEFAULT_PORT = 18744
DEFAULT_HOST = "127.0.0.1"


def is_loopback_host(host: str) -> bool:
    """Return True only if host is a loopback address or 'localhost'."""
    h = (host or "").strip().lower()
    if h == "localhost":
        return True
    try:
        return ipaddress.ip_address(h).is_loopback
    except ValueError:
        return False


def read_secret_file(path: Path) -> tuple[str | None, str | None]:
    """Read a trimmed secret from a mode-0600 regular file.

    Refuses symlinks (does not follow them), non-regular files, and files
    open to group or others. Returns (value, None) on success or
    (None, error_code) on failure. Never includes the file's contents in
    any error string.
    """
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return None, "missing"
    except OSError:
        return None, "unreadable"

    if stat.S_ISLNK(st.st_mode):
        return None, "symlink"

    if not stat.S_ISREG(st.st_mode):
        return None, "not_regular_file"

    if st.st_mode & 0o077:
        return None, "insecure_permissions"

    flags = os.O_RDONLY
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    try:
        fd = os.open(path, flags)
    except FileNotFoundError:
        return None, "missing"
    except OSError:
        return None, "unreadable"

    try:
        opened = os.fstat(fd)
        if not stat.S_ISREG(opened.st_mode) or opened.st_mode & 0o077:
            return None, "insecure_permissions" if opened.st_mode & 0o077 else "not_regular_file"
        with os.fdopen(fd, "r", encoding="utf-8") as fh:
            fd = -1
            value = fh.read().strip()
    except OSError:
        return None, "unreadable"
    finally:
        if fd >= 0:
            try:
                os.close(fd)
            except OSError:
                pass

    if not value:
        return None, "empty"

    return value, None


@dataclass(frozen=True)
class Config:
    run_dir: Path
    bind_host: str
    port: int
    db_path: Path
    bridge_token_path: Path
    return_token_path: Path
    webhook_url_path: Path
    webhook_secret_path: Path
    webhook_url_env: str | None
    webhook_secret_env: str | None
    allow_loopback_http: bool
    retry_max_attempts: int
    retry_base_delay_s: float
    retry_max_delay_s: float
    webhook_timeout_s: float
    max_in_flight: int
    max_per_hour: int
    max_prompt_bytes: int
    webhook_prompt_excerpt_bytes: int
    dispatch_ttl_s: float
    expiry_tick_s: float

    @classmethod
    def from_env(cls, env: dict[str, str] | None = None) -> "Config":
        e = os.environ if env is None else env
        run_dir = Path(
            os.path.expanduser(e.get("GROKBOT_PROVIDER_RUN_DIR", str(DEFAULT_RUN_DIR)))
        )
        bind_host = e.get("GROKBOT_PROVIDER_HOST", DEFAULT_HOST).strip() or DEFAULT_HOST
        if not is_loopback_host(bind_host):
            raise ValueError(
                f"GROKBOT_PROVIDER_HOST must be a loopback address, got {bind_host!r}"
            )
        port = int(e.get("GROKBOT_PROVIDER_PORT", str(DEFAULT_PORT)))
        db_path = Path(
            os.path.expanduser(
                e.get("GROKBOT_PROVIDER_DB_PATH", str(run_dir / "dispatches.sqlite3"))
            )
        )
        bridge_token_path = Path(
            os.path.expanduser(
                e.get("GROKBOT_BRIDGE_TOKEN_PATH", str(run_dir / "bridge-token"))
            )
        )
        return_token_path = Path(
            os.path.expanduser(
                e.get("GROKBOT_RETURN_TOKEN_PATH", str(run_dir / "return-token"))
            )
        )
        webhook_url_path = Path(
            os.path.expanduser(
                e.get("GROKBOT_WEBHOOK_URL_PATH", str(run_dir / "webhook-url"))
            )
        )
        webhook_secret_path = Path(
            os.path.expanduser(
                e.get("GROKBOT_WEBHOOK_SECRET_PATH", str(run_dir / "webhook-secret"))
            )
        )
        return cls(
            run_dir=run_dir,
            bind_host=bind_host,
            port=port,
            db_path=db_path,
            bridge_token_path=bridge_token_path,
            return_token_path=return_token_path,
            webhook_url_path=webhook_url_path,
            webhook_secret_path=webhook_secret_path,
            webhook_url_env=(e.get("GROKBOT_WEBHOOK_URL") or "").strip() or None,
            webhook_secret_env=(e.get("GROKBOT_WEBHOOK_SECRET") or "").strip() or None,
            allow_loopback_http=e.get("GROKBOT_ALLOW_LOOPBACK_HTTP", "0") == "1",
            retry_max_attempts=max(1, int(e.get("GROKBOT_RETRY_MAX_ATTEMPTS", "5"))),
            retry_base_delay_s=max(0.0, float(e.get("GROKBOT_RETRY_BASE_DELAY_S", "1.0"))),
            retry_max_delay_s=max(0.0, float(e.get("GROKBOT_RETRY_MAX_DELAY_S", "30.0"))),
            webhook_timeout_s=max(1.0, float(e.get("GROKBOT_WEBHOOK_TIMEOUT_S", "15.0"))),
            max_in_flight=max(1, int(e.get("GROKBOT_MAX_IN_FLIGHT", "3"))),
            max_per_hour=max(1, int(e.get("GROKBOT_MAX_PER_HOUR", "30"))),
            max_prompt_bytes=max(1024, int(e.get("GROKBOT_MAX_PROMPT_BYTES", "65536"))),
            webhook_prompt_excerpt_bytes=max(
                256, int(e.get("GROKBOT_WEBHOOK_PROMPT_EXCERPT_BYTES", "4096"))
            ),
            dispatch_ttl_s=max(1.0, float(e.get("GROKBOT_DISPATCH_TTL_S", "1800"))),
            expiry_tick_s=max(0.05, float(e.get("GROKBOT_EXPIRY_TICK_S", "15"))),
        )

    def resolve_webhook(self) -> tuple[str | None, str | None, str | None]:
        """Resolve (url, secret, error_reason) at call time.

        File-based mode-0600 secrets take precedence over env vars if the file
        exists; env vars serve as fallback when no file is present.
        """
        url, url_err = self._resolve_one(self.webhook_url_path, self.webhook_url_env, "webhook_url")
        if url_err:
            return None, None, url_err

        secret, secret_err = self._resolve_one(
            self.webhook_secret_path, self.webhook_secret_env, "webhook_secret"
        )
        if secret_err:
            return None, None, secret_err

        assert url is not None and secret is not None
        parsed = urlparse(url)
        if parsed.scheme == "https" and parsed.hostname:
            return url, secret, None
        if (
            self.allow_loopback_http
            and parsed.scheme == "http"
            and parsed.hostname
            and is_loopback_host(parsed.hostname)
        ):
            return url, secret, None
        return None, None, "webhook_url_must_be_https"

    def _resolve_one(
        self, path: Path, env_value: str | None, label: str
    ) -> tuple[str | None, str | None]:
        val, err = read_secret_file(path)
        if val is not None:
            return val, None
        if err == "missing" and env_value:
            return env_value, None
        return None, f"{label}_{err or 'missing'}"

    def load_tokens(self) -> dict[str, str]:
        """Load bearer tokens mapped to principals ('bridge', 'return').

        Missing, empty, loosely-permissioned, or symlinked files mint no
        principal (fail closed). Identical bridge and return tokens mint
        neither principal.
        """
        loaded: dict[str, str] = {}
        for principal, path in (
            ("bridge", self.bridge_token_path),
            ("return", self.return_token_path),
        ):
            val, err = read_secret_file(path)
            if val is not None and err is None:
                loaded[principal] = val

        bridge = loaded.get("bridge")
        ret = loaded.get("return")
        if bridge is not None and ret is not None and bridge == ret:
            return {}

        return {token: principal for principal, token in loaded.items()}
