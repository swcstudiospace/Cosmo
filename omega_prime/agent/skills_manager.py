"""Skills management: catalogue, validation, enable state, usage (ports).

MIT ports from Hermes Agent (``tools/skills_hub.py``, ``tools/skill_manager_tool.py``
-- matrix C29) layered with oh-my-pi's skills machinery
(``capability/skill.ts`` / ``extensibility/skills.ts`` -- B50) and its
autolearn bookkeeping (``autolearn/managed-skills.ts`` -- B51). Hermes:
(c) 2025 Nous Research; oh-my-pi: (c) 2025 Mario Zechner,
(c) 2025-2026 Can Bölük, (c) 2026 Stencil Labs, Inc.; both MIT.

Omega Prime's SKILL.md format is the invariant (matrix A8): this manager
works over OP-format skills only. It discovers skills across roots,
validates their frontmatter and ``<skill>`` body marker, searches the
catalogue, and keeps enable/disable + usage state in one JSON file.
Network hub operations (install from a remote hub) are NOT ported: OP
skills arrive through the repository, and a manager that fetches code
from the network does not belong in the agent core. Autolearn here is
bookkeeping -- usage counts the curator can act on -- never self-editing.
"""

from __future__ import annotations

import copy
import hashlib
import hmac
import json
import os
import re
import tempfile
import threading
from contextlib import contextmanager, suppress
from dataclasses import dataclass
from pathlib import Path

_STATE_LOCKS: dict[str, threading.RLock] = {}
_STATE_LOCKS_GUARD = threading.Lock()


def _state_lock_for(path) -> threading.RLock:
    key = str(Path(path).resolve())
    with _STATE_LOCKS_GUARD:
        return _STATE_LOCKS.setdefault(key, threading.RLock())


_FRONTMATTER = re.compile(r"\A---\n(.*?)\n---\n", re.DOTALL)
_SKILL_TAG = re.compile(r"<skill\s+name=\"([^\"]+)\"")


def parse_frontmatter(text: str) -> dict:
    """Parse the simple YAML frontmatter OP skills use.

    Handles scalar keys and inline ``[a, b]`` lists -- the full shape of
    OP's skill frontmatter. Returns {} when no frontmatter block exists.
    """
    match = _FRONTMATTER.match(text)
    if match is None:
        return {}
    data: dict = {}
    for line in match.group(1).splitlines():
        key, sep, value = line.partition(":")
        if not sep:
            continue
        value = value.strip()
        if value.startswith("[") and value.endswith("]"):
            data[key.strip()] = [
                item.strip() for item in value[1:-1].split(",") if item.strip()
            ]
        else:
            data[key.strip()] = value
    return data


@dataclass
class SkillRecord:
    name: str
    description: str
    bots: tuple[str, ...]
    path: Path
    root: Path
    enabled: bool = True
    uses: int = 0


def skill_enable_binding(name: str, content: bytes | str) -> str:
    """Digest an approval must be bound to for enabling this exact skill body."""
    data = content.encode("utf-8") if isinstance(content, str) else bytes(content)
    return hashlib.sha256(b"enable\0" + name.encode("utf-8") + b"\0" + data).hexdigest()


def skill_enable_detail(name: str, content: bytes | str) -> str:
    """Describable payload an enable approval's detail must match."""
    text = (
        content.decode("utf-8")
        if isinstance(content, (bytes, bytearray))
        else str(content)
    )
    return f"enable\0{name}\0{text}"


def skill_disable_detail(name: str) -> str:
    """Describable payload a disable approval's detail must match."""
    return f"disable\0{name}"


def skill_disable_binding(name: str) -> str:
    """Digest a disable approval must be bound to for this exact skill."""
    return hashlib.sha256(skill_disable_detail(name).encode("utf-8")).hexdigest()


def _validate_skill_text(text: str, path: Path) -> list[str]:
    """Problems with one SKILL.md's already-read text (no re-read)."""
    problems: list[str] = []
    frontmatter = parse_frontmatter(text)
    if not frontmatter:
        problems.append("missing frontmatter block")
        return problems
    name = frontmatter.get("name", "")
    if not name:
        problems.append("frontmatter has no name")
    elif name != path.parent.name:
        problems.append(f"frontmatter name {name!r} != directory {path.parent.name!r}")
    if not frontmatter.get("description"):
        problems.append("frontmatter has no description")
    tag = _SKILL_TAG.search(text)
    if tag is None:
        problems.append("body has no <skill name=...> element")
    elif name and tag.group(1) != name:
        problems.append(f"<skill> name {tag.group(1)!r} != frontmatter name {name!r}")
    return problems


def validate_skill(path: Path) -> list[str]:
    """Problems with one SKILL.md (empty list = valid OP-format skill)."""
    if not path.exists():
        return [f"{path} does not exist"]
    return _validate_skill_text(path.read_text(encoding="utf-8"), path)


class SkillsManager:
    """Catalogue + state over one or more OP skills roots."""

    def __init__(
        self,
        roots: list[Path],
        state_path: Path | None = None,
        approval_gate=None,
        **kwargs,
    ):
        if approval_gate is None:
            approval_gate = kwargs.pop("gate", None)
        if kwargs:
            raise TypeError(f"unknown SkillsManager arguments: {sorted(kwargs)}")
        self._roots = [Path(root) for root in roots]
        self._state_path = state_path
        self._approval_gate = approval_gate
        self._state: dict = {
            "disabled": [],
            "uses": {},
            "enabled": [],
            "enabled_bindings": {},
        }
        self._base_state = copy.deepcopy(self._state)
        self._loaded_digest = None
        if state_path is not None and state_path.exists():
            raw = state_path.read_bytes()
            loaded = json.loads(raw.decode("utf-8"))
            if isinstance(loaded, dict):
                self._state.update(loaded)
                self._strip_unverifiable_bindings(self._state)
                self._base_state = copy.deepcopy(self._state)
                self._loaded_digest = hashlib.sha256(raw).hexdigest()

    def _auth_key(self, *, create: bool = False) -> bytes | None:
        # Derive the HMAC key from the ApprovalGate's secrets held in
        # memory (the JsonRuleStore pattern), never from a sibling
        # ".authkey" file: a pre-existing file is unauthenticated, so
        # trusting it lets a planted known key + forged state enable a
        # skill with no approval. No secret configured -> None (fail
        # closed); no file is created, so a crash cannot strand an
        # empty/ephemeral key that silently invalidates bindings.
        gate = getattr(self, "_approval_gate", None)
        if gate is None:
            return None
        parts: list[str] = []
        tokens = getattr(gate, "_approver_tokens", None)
        if isinstance(tokens, dict):
            parts.extend(str(tokens[k]) for k in sorted(tokens, key=str) if tokens[k])
        decider = getattr(gate, "_decider_token", None)
        if decider:
            parts.append(str(decider))
        if not parts:
            return None
        return hashlib.sha256("\0".join(parts).encode("utf-8")).digest()

    def _enable_auth(
        self, name: str, data: bytes | str, *, create: bool = False, path=None
    ) -> str | None:
        key = self._auth_key(create=create)
        if not key:
            return None
        raw = data.encode("utf-8") if isinstance(data, str) else bytes(data)
        extra = b""
        if path is not None:
            # Bind to this exact file identity (device + inode) and the
            # approved bytes (already in the HMAC), not timestamps: a
            # touch/chmod or checkout rewriting the same bytes on the
            # same inode must not invalidate an approval for unchanged
            # content, while a deleted-then-recreated file (new inode)
            # does not resurrect a stale binding.
            try:
                st = Path(path).stat()
                extra = f"\0{st.st_dev}:{st.st_ino}".encode()
            except OSError:
                return None
        return hmac.new(
            key,
            b"enable\0" + name.encode("utf-8") + b"\0" + raw + extra,
            hashlib.sha256,
        ).hexdigest()

    def _strip_unverifiable_bindings(self, state: dict) -> None:
        # Fail closed on load: enabled_bindings that cannot be validated
        # (no gate secret available) must not be honoured or carried
        # into a later save as if legitimately recorded.
        bindings = state.get("enabled_bindings") or {}
        if not isinstance(bindings, dict) or not bindings:
            return
        if self._auth_key() is not None:
            return
        names = {Path(str(k)).parent.name for k in bindings}
        state["enabled_bindings"] = {}
        enabled = state.get("enabled")
        if isinstance(enabled, list):
            state["enabled"] = [n for n in enabled if n not in names]

    def _reload_state(self) -> None:
        """Refresh in-memory state from disk so a stale manager cannot
        resurrect enable/disable decisions made by another manager."""
        if self._state_path is None:
            return
        if not self._state_path.exists():
            self._state = {
                "disabled": [],
                "uses": {},
                "enabled": [],
                "enabled_bindings": {},
            }
            self._base_state = copy.deepcopy(self._state)
            self._loaded_digest = None
            return
        raw = self._state_path.read_bytes()
        loaded = json.loads(raw.decode("utf-8"))
        if isinstance(loaded, dict):
            fresh: dict = {
                "disabled": [],
                "uses": {},
                "enabled": [],
                "enabled_bindings": {},
            }
            fresh.update(loaded)
            self._strip_unverifiable_bindings(fresh)
            self._state = fresh
            self._base_state = copy.deepcopy(fresh)
            self._loaded_digest = hashlib.sha256(raw).hexdigest()

    @contextmanager
    def _cross_process_lock(self):
        # Per-process lock is insufficient: serialize writers across
        # processes with flock on a sibling lock file so the merge +
        # write is atomic w.r.t. other managers/processes (CAS-like:
        # digest is re-read and merged under the lock at write time).
        if self._state_path is None:
            yield
            return
        lock_path = self._state_path.parent / (self._state_path.name + ".lock")
        # Fail closed: without a cross-process lock the merge+write
        # below can lose concurrent updates, so never proceed unlocked.
        lock_path.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o644)
        try:
            try:
                import fcntl

                fcntl.flock(fd, fcntl.LOCK_EX)
            except ImportError:
                try:
                    import msvcrt

                    os.lseek(fd, 0, os.SEEK_SET)
                    msvcrt.locking(fd, msvcrt.LK_LOCK, 1)  # type: ignore[attr-defined]
                except ImportError as exc:
                    raise OSError(
                        "cross-process state lock unavailable on this platform"
                    ) from exc
            yield
        finally:
            try:
                try:
                    import fcntl

                    fcntl.flock(fd, fcntl.LOCK_UN)
                except ImportError:
                    try:
                        import msvcrt

                        os.lseek(fd, 0, os.SEEK_SET)
                        msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)  # type: ignore[attr-defined]
                    except Exception:
                        pass
            except Exception:
                pass
            os.close(fd)

    def _validate_merged_bindings(self) -> None:
        # Re-validate enable bindings against current disk records:
        # a binding for a now-disabled skill, or one whose SKILL.md
        # bytes changed, must not resurrect the skill.
        disabled = set(self._state.get("disabled", []) or [])
        enabled = self._state.get("enabled", [])
        if isinstance(enabled, list):
            self._state["enabled"] = [n for n in enabled if n not in disabled]
        bindings = self._state.get("enabled_bindings") or {}
        if not isinstance(bindings, dict):
            return
        if bindings and self._auth_key() is None:
            # Fail closed on save: without a gate secret no binding in
            # the merged state can be validated, so none may be
            # persisted (record_use on a gate-less/stale manager must
            # not silently carry unverifiable enables into disk state).
            _names = {Path(str(k)).parent.name for k in bindings}
            bindings.clear()
            _en = self._state.get("enabled")
            if isinstance(_en, list):
                self._state["enabled"] = [n for n in _en if n not in _names]
            return
        for key in list(bindings):
            path = Path(str(key))
            name = path.parent.name
            if name in disabled:
                bindings.pop(key, None)
                continue
            if path.name != "SKILL.md" or not path.exists():
                bindings.pop(key, None)
                _en3 = self._state.get("enabled")
                if isinstance(_en3, list) and name in _en3:
                    self._state["enabled"] = [n for n in _en3 if n != name]
                continue
            try:
                data = path.read_bytes()
                text = data.decode("utf-8")
            except (OSError, UnicodeDecodeError):
                bindings.pop(key, None)
                continue
            real_name = str(parse_frontmatter(text).get("name") or name)
            auth = self._enable_auth(real_name, data, path=path)
            if auth is None:
                # No gate secret to validate against: fail closed by
                # dropping the unverifiable binding (and its enabled
                # entry) instead of persisting it intact.
                bindings.pop(key, None)
                _en2 = self._state.get("enabled")
                if isinstance(_en2, list) and real_name in _en2:
                    self._state["enabled"] = [n for n in _en2 if n != real_name]
                continue
            if real_name in disabled:
                bindings.pop(key, None)
            elif not hmac.compare_digest(str(bindings.get(key, "")), auth):
                # Mismatch disables the skill in discover() but must not
                # destroy the binding: restoring the approved bytes on
                # the bound inode revalidates without fresh approval.
                pass

    def _save_state(self) -> None:
        if self._state_path is None:
            return
        lock = _state_lock_for(self._state_path)
        with lock, self._cross_process_lock():
            self._merge_disk_changes()
            self._validate_merged_bindings()
            self._write_state_locked()

    def _merge_disk_changes(self) -> None:
        if self._state_path is None or not self._state_path.exists():
            if getattr(self, "_loaded_digest", None) is not None:
                fresh: dict = {
                    "disabled": [],
                    "uses": {},
                    "enabled": [],
                    "enabled_bindings": {},
                }
                self._apply_diff(fresh)
                self._state = fresh
            return
        raw = self._state_path.read_bytes()
        digest = hashlib.sha256(raw).hexdigest()
        if digest == getattr(self, "_loaded_digest", None):
            return
        loaded = json.loads(raw.decode("utf-8"))
        fresh = {"disabled": [], "uses": {}, "enabled": [], "enabled_bindings": {}}
        if isinstance(loaded, dict):
            fresh.update(loaded)
        self._apply_diff(fresh)
        self._state = fresh

    def _apply_diff(self, fresh: dict) -> None:
        base = getattr(self, "_base_state", {}) or {}
        for key, value in self._state.items():
            if isinstance(value, dict):
                target = fresh.get(key)
                if not isinstance(target, dict):
                    target = {}
                    fresh[key] = target
                for k in (
                    list(base.get(key, {})) if isinstance(base.get(key), dict) else []
                ):
                    if k not in value:
                        target.pop(k, None)
                for k, v in value.items():
                    if not isinstance(base.get(key), dict) or base[key].get(k) != v:
                        # uses are counters: apply delta, not overwrite
                        if (
                            key == "uses"
                            and k in target
                            and isinstance(base.get(key), dict)
                        ):
                            target[k] = (
                                int(target.get(k, 0))
                                + int(v)
                                - int(base[key].get(k, 0))
                            )
                        else:
                            target[k] = copy.deepcopy(v)
            elif isinstance(value, list):
                base_list = base.get(key, []) if isinstance(base.get(key), list) else []
                removed = [x for x in base_list if x not in value]
                added = [x for x in value if x not in base_list]
                cur = (
                    [x for x in fresh.get(key, []) if x not in removed]
                    if isinstance(fresh.get(key), list)
                    else []
                )
                for x in added:
                    if x not in cur:
                        cur.append(x)
                # deterministic order for the known list keys
                fresh[key] = (
                    sorted(cur, key=str) if key in ("disabled", "enabled") else cur
                )
            else:
                fresh[key] = copy.deepcopy(value)
        for key in base:
            if key not in self._state:
                fresh.pop(key, None)

    def _write_state_locked(self) -> None:
        # Atomic, durable replace: a crash must never leave a torn
        # state file losing an already-consumed enable approval.
        payload = json.dumps(self._state, indent=2) + "\n"
        assert self._state_path is not None
        directory = self._state_path.parent
        fd, tmp_name = tempfile.mkstemp(dir=str(directory), suffix=".tmp")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as handle:
                handle.write(payload)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(tmp_name, self._state_path)
        except BaseException:
            with suppress(OSError):
                os.unlink(tmp_name)
            raise
        try:
            dir_fd = os.open(str(directory), os.O_RDONLY)
            try:
                os.fsync(dir_fd)
            finally:
                os.close(dir_fd)
        except OSError:
            pass
        self._base_state = copy.deepcopy(self._state)
        self._loaded_digest = hashlib.sha256(payload.encode("utf-8")).hexdigest()

    def discover(self) -> list[SkillRecord]:
        """Every ``<root>/<skill>/SKILL.md``, in root then name order."""
        self._reload_state()
        records: list[SkillRecord] = []
        disabled = set(self._state.get("disabled", []))
        # F-7: a file appearing under a skills root is NOT auto-enabled.
        # Only skills explicitly enabled in state surface as enabled, so
        # an unapproved direct write cannot become a live skill.
        bindings = self._state.get("enabled_bindings") or {}
        if not isinstance(bindings, dict):
            bindings = {}
        uses = self._state.get("uses", {})
        for root in self._roots:
            if not root.exists():
                continue
            for skill_md in sorted(root.glob("*/SKILL.md")):
                try:
                    data = skill_md.read_bytes()
                    text = data.decode("utf-8")
                    problems = _validate_skill_text(text, skill_md)
                except (OSError, UnicodeDecodeError):
                    data, text, problems = b"", "", ["unreadable skill document"]
                frontmatter = parse_frontmatter(text)
                name = str(frontmatter.get("name") or skill_md.parent.name)
                bots = frontmatter.get("bots", [])
                records.append(
                    SkillRecord(
                        name=name,
                        description=str(frontmatter.get("description", "")),
                        bots=tuple(bots) if isinstance(bots, list) else (str(bots),),
                        path=skill_md,
                        root=root,
                        enabled=(
                            not problems
                            and self._enable_auth(name, data, path=skill_md.resolve())
                            is not None
                            and hmac.compare_digest(
                                str(bindings.get(str(skill_md.resolve()), "")),
                                self._enable_auth(name, data, path=skill_md.resolve())
                                or "",
                            )
                            and name not in disabled
                        ),
                        uses=int(uses.get(name, 0)),
                    )
                )
        return records

    def search(self, query: str, *, limit: int = 10) -> list[SkillRecord]:
        """Term-overlap ranking over name + description."""
        terms = {term for term in re.split(r"\W+", query.lower()) if term}
        if not terms:
            return []
        scored: list[tuple[int, str, SkillRecord]] = []
        for record in self.discover():
            if not record.enabled:
                continue
            haystack = f"{record.name} {record.description}".lower()
            score = sum(1 for term in terms if term in haystack)
            if score:
                scored.append((score, record.name, record))
        scored.sort(key=lambda item: (-item[0], item[1]))
        return [record for _score, _name, record in scored[:limit]]

    def set_enabled(self, name: str, enabled: bool, **kwargs) -> bool:
        # Per-call gate overrides are never honoured: only the gate the
        # manager was configured with may authorize enabling.
        kwargs.pop("approval_gate", None)
        kwargs.pop("gate", None)
        records = {record.name: record for record in self.discover()}
        if name not in records:
            return False
        gate = getattr(self, "_approval_gate", None)
        if gate is None:
            raise PermissionError(
                "changing skill enable state requires an approved ApprovalGate request"
            )
        req_id = None
        for key in (
            "approval_request_id",
            "approval_id",
            "approved_request_id",
            "request_id",
        ):
            if kwargs.get(key):
                req_id = kwargs[key]
                break
        if enabled:
            try:
                raw = records[name].path.read_bytes()
                text = raw.decode("utf-8")
            except (OSError, UnicodeDecodeError) as exc:
                raise PermissionError(
                    f"cannot read skill {name!r} to bind approval"
                ) from exc
            problems = _validate_skill_text(text, records[name].path)
            if problems:
                raise PermissionError(
                    f"cannot enable invalid skill {name!r}: {'; '.join(problems)}"
                )
            binding = skill_enable_binding(name, raw)
            expected_detail = skill_enable_detail(name, raw)
        else:
            binding = skill_disable_binding(name)
            expected_detail = skill_disable_detail(name)

        def _check(candidate, *, require_approved: bool = False) -> None:
            if candidate is None:
                raise PermissionError(
                    f"no approved approval request to {'enable' if enabled else 'disable'} skill {name!r}"
                )
            if require_approved:
                state = getattr(candidate, "state", None)
                if (
                    state is not None
                    and getattr(state, "value", str(state)) != "approved"
                ):
                    raise PermissionError(
                        f"no approved approval request for skill {name!r}"
                    )
            subject = getattr(candidate, "subject", None)
            if subject is not None and subject != name:
                raise PermissionError(
                    f"approval is bound to another skill, not {name!r}"
                )
            if (getattr(candidate, "detail", "") or "") != expected_detail:
                raise PermissionError(
                    "approval detail does not describe this skill change"
                )
            if (getattr(candidate, "binding", "") or "") != binding:
                raise PermissionError("approval is bound to a different skill change")

        peeked = None
        peek_available = False
        if req_id and hasattr(gate, "get"):
            peeked = gate.get(req_id)
            peek_available = True
        elif hasattr(gate, "find_approved"):
            try:
                peeked = gate.find_approved(name, binding=binding)
            except TypeError:
                peeked = gate.find_approved(name)
            peek_available = True
        if peek_available:
            if peeked is None:
                raise PermissionError(
                    f"no approved approval request for skill {name!r}"
                )
            _check(peeked, require_approved=True)
        if (
            enabled
            and self._enable_auth(
                name, raw, create=True, path=records[name].path.resolve()
            )
            is None
        ):
            # Refuse before consuming the one-time approval: without a
            # gate secret no durable binding can be recorded, so
            # enabling would burn the approval and never take effect.
            raise PermissionError(
                "enabling a skill requires an ApprovalGate with a configured decider secret"
            )
        if enabled:
            # Re-verify the exact approved bytes BEFORE consuming the
            # one-time approval (peek/reverify pattern): a concurrent
            # change must refuse without burning the approval.
            try:
                pre_raw = records[name].path.read_bytes()
            except (OSError, UnicodeDecodeError) as exc:
                raise PermissionError(
                    f"cannot read skill {name!r} before approval consumption"
                ) from exc
            if pre_raw != raw:
                raise PermissionError(
                    f"skill {name!r} changed between approval and enable; refusing"
                )
        try:
            approved = gate.consume_approved(name, binding=binding, request_id=req_id)
        except PermissionError:
            raise
        except Exception as exc:
            raise PermissionError(
                f"no approved approval request for skill {name!r}"
            ) from exc
        _check(approved)
        # Refresh from disk after approval: a concurrent manager may
        # have committed between discover() and here; apply this
        # change on top of fresh state, not the stale snapshot.
        self._reload_state()
        state_before = copy.deepcopy(self._state)
        disabled = set(self._state.get("disabled", []))
        enabled_set = set(self._state.get("enabled", []))
        bindings = self._state.get("enabled_bindings") or {}
        if not isinstance(bindings, dict):
            bindings = {}
        record = records[name]
        key = str(record.path.resolve())
        if enabled:
            # Bind to the exact bytes approved, never a fresh re-read:
            # a swap since validation must not be enabled.
            try:
                current_raw = record.path.read_bytes()
            except (OSError, UnicodeDecodeError) as exc:
                raise PermissionError(
                    f"cannot read skill {name!r} after approval"
                ) from exc
            if current_raw != raw:
                raise PermissionError(
                    f"skill {name!r} changed between approval and enable; refusing"
                )
            disabled.discard(name)
            enabled_set.add(name)
            auth = self._enable_auth(name, raw, create=True, path=record.path.resolve())
            if auth is None:
                raise PermissionError(
                    "enabling a skill requires an ApprovalGate with a configured decider secret"
                )
            bindings[key] = auth
        else:
            disabled.add(name)
            enabled_set.discard(name)
            for k in [k for k, v in bindings.items()]:
                if k == key:
                    bindings.pop(k, None)
            # also drop any same-name bindings under other roots paths stored by name lookup impossible; path key above covers this record
        self._state["disabled"] = sorted(disabled)
        self._state["enabled"] = sorted(enabled_set)
        self._state["enabled_bindings"] = bindings
        try:
            self._save_state()
        except BaseException:
            self._state = state_before
            raise
        return True

    def record_use(self, name: str) -> bool:
        """Autolearn bookkeeping: count a use; never edits the skill."""
        known = {record.name for record in self.discover()}
        if name not in known:
            return False
        self._reload_state()
        uses = self._state.setdefault("uses", {})
        uses[name] = int(uses.get(name, 0)) + 1
        self._save_state()
        return True

    def unused(self) -> list[str]:
        """Skills with zero recorded uses (curator input, not an action)."""
        records = self.discover()
        uses = self._state.get("uses", {})
        return [record.name for record in records if int(uses.get(record.name, 0)) == 0]


__all__ = [
    "SkillRecord",
    "SkillsManager",
    "parse_frontmatter",
    "skill_disable_binding",
    "skill_disable_detail",
    "skill_enable_binding",
    "skill_enable_detail",
    "validate_skill",
]
