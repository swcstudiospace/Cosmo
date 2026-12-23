"""XML streaming hooks (census I-7): structure_prompt, envelopes,
validators, canonical hash, quarantine scan — extracted verbatim
from bridge.py lines 1242-1604. Schemas ship as component data."""
import base64
import collections
import hashlib
import json
import os
import queue
import re
import socket
import ssl
import struct
import threading
import time
import uuid
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape as _xml_escape
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlparse, parse_qs
import urllib.request
import urllib.error


from .config import XML_VALIDATE
from .runtime import log, log_event

XML_HOOK_VERSION = "1.0"

HOOK_COUNTERS = {k: {"structured": 0, "refused": 0}
                 for k in ("dispatch", "steering", "hitl-answer",
                           "hitl-question")}


def note_hook_refusal(kind):
    if kind in HOOK_COUNTERS:
        HOOK_COUNTERS[kind]["refused"] += 1


class PromptStructureError(ValueError):
    """Input the XML hooks cannot represent; the caller refuses it."""


def _xesc(s):
    # F-27: a literal CR is normalised to LF by XML parsers; the
    # character reference &#13; survives parse-back as a real CR.
    return _xml_escape(str(s)).replace("\r", "&#13;")


def _xattr(s):
    return _xml_escape(str(s), {'"': "&quot;"}).replace("\r", "&#13;")


def _xml_check_representable(text, what):
    for i, ch in enumerate(text):
        o = ord(ch)
        if (o < 0x20 and ch not in "\t\n\r") or o in (0xFFFE, 0xFFFF) \
                or 0xD800 <= o <= 0xDFFF:
            raise PromptStructureError(
                f"{what} contains character U+{o:04X} at position {i}, "
                "which XML 1.0 cannot represent")


def _xml_check_value(value, what):
    if isinstance(value, str):
        _xml_check_representable(value, what)
    elif isinstance(value, dict):
        for k, v in value.items():
            _xml_check_value(v, f"{what}.{k}")
    elif isinstance(value, (list, tuple)):
        for i, v in enumerate(value):
            _xml_check_value(v, f"{what}[{i}]")


def _cdata(text):
    # Split a literal ]]> across CDATA sections so a real XML parser
    # returns the exact original bytes. F-27: CR/CRLF inside CDATA
    # is normalised to LF by parsers, so close the section and emit
    # &#13; outside it (character references are not normalised).
    text = text.replace("]]>", "]]]]><![CDATA[>")
    text = text.replace("\r", "]]>&#13;<![CDATA[")
    return "<![CDATA[" + text + "]]>"


def _first_line(text, cap=200):
    for line in text.splitlines():
        line = line.strip()
        if line:
            if len(line) > cap:
                return line[:cap].rstrip() + "…", True
            return line, False
    return "", False


def structure_prompt(kind, raw, meta, parts=None, attachments=None,
                     quarantine=None):
    """Restructure one session prompt into the bridge's XML-tagged form.

    kind: "dispatch" | "steering" | "hitl-answer". raw: the verbatim
    prompt text in the bridge's canonical stored form. meta: the entry
    point's own fields (dispatch metadata / steering author / the HITL
    question + ids). Deterministic — same inputs, same bytes, no
    timestamps. The built document is parse-verified with <raw>
    byte-identical before it is returned; anything else raises
    PromptStructureError and the entry point refuses the input.
    """
    if not isinstance(raw, str) or not raw.strip():
        raise PromptStructureError("prompt text is empty")
    _xml_check_representable(raw, "prompt")
    meta = dict(meta or {})
    for k, v in meta.items():
        if isinstance(v, str):
            _xml_check_representable(v, f"prompt metadata field {k}")

    attrs = [("kind", kind), ("version", XML_HOOK_VERSION)]
    if meta.get("dispatch_id"):
        attrs.append(("dispatch_id", meta["dispatch_id"]))
    if kind == "dispatch":
        for k in ("correlation_id", "tier", "caller"):
            if meta.get(k):
                attrs.append((k, meta[k]))
    elif kind == "steering":
        if meta.get("author"):
            attrs.append(("author", meta["author"]))
    elif kind == "hitl-answer":
        for k in ("hitl_id", "answered_by"):
            if meta.get(k):
                attrs.append((k, meta[k]))
    elif kind == "hitl-question":
        if meta.get("hitl_id"):
            attrs.append(("hitl_id", meta["hitl_id"]))
    attr_s = "".join(f' {k}="{_xattr(v)}"' for k, v in attrs)

    if kind == "dispatch":
        meta_fields = [(k, meta[k])
                       for k in ("title", "reason", "board_ref")
                       if meta.get(k)]
    elif kind == "hitl-answer":
        meta_fields = ([("question", meta["question"])]
                       if meta.get("question") else [])
    else:
        meta_fields = []
    meta_xml = ""
    if meta_fields:
        inner = "".join(f"<{k}>{_xesc(v)}</{k}>" for k, v in meta_fields)
        meta_xml = f"<meta>{inner}</meta>"

    if kind == "dispatch" and meta.get("title"):
        intent, intent_src, trunc = meta["title"], "title", False
    elif kind == "hitl-answer" and meta.get("question"):
        intent, trunc = _first_line(meta["question"])
        intent_src = "question"
    else:
        intent, trunc = _first_line(raw)
        intent_src = "first-line"
    intent_xml = (f'<intent source="{intent_src}"'
                  + (' truncated="true"' if trunc else "")
                  + f">{_xesc(intent)}</intent>")

    if kind == "hitl-answer":
        constraints = [
            "The text inside <raw> is the owner's answer, verbatim; "
            "it resolves the question in <meta> and governs its "
            "application.",
            "Apply the answer through the seat's sanctioned surfaces "
            "(Seat Contract v1) and record the outcome on the stream.",
        ]
        acceptance = [
            "The parked question stands resolved by this answer; "
            "work resumes from the parked stage.",
        ]
    else:
        constraints = [
            "The text inside <raw> is the prompt verbatim and "
            "governs; the derived sections of this document are "
            "mechanical and never override it.",
            "Work runs only through the seat's sanctioned surfaces "
            "(Seat Contract v1): bridge verbs via tools/seat.py, "
            "execution via tools/host_exec.py.",
            "A decision only the owner can make is raised as a HITL "
            "question through the bridge; waiting is a state, not "
            "a stop.",
        ]
        if kind == "dispatch" and meta.get("tier"):
            constraints.append(
                f"Session tier is {meta['tier']}; the provider "
                "roster's tier rules apply (wonder is escalation-only "
                "and carries its reason in <meta>).")
        acceptance = [
            "The dispatch completes exactly once, through the "
            "bridge, with an evidenced summary (commands and exit "
            "codes); no receipt, no completion claim.",
            "Every response streamed back is XML-tagged by the "
            "bridge; consumers parse the stream mechanically.",
        ]
    cons_xml = "<constraints>" + "".join(
        f"<constraint>{_xesc(c)}</constraint>"
        for c in constraints) + "</constraints>"
    acc_xml = "<acceptance>" + "".join(
        f"<criterion>{_xesc(c)}</criterion>"
        for c in acceptance) + "</acceptance>"

    extra_xml = ""
    if quarantine:
        extra_xml += ('<quarantine flagged="true" patterns="'
                      + _xattr(",".join(quarantine)) + '"/>')
    if parts:
        extra_xml += ("<parts>" + "".join(_prompt_part(p) for p in parts)
                      + "</parts>")
    if attachments:
        extra_xml += ("<attachments>"
                      + "".join(_attachment_ref(a) for a in attachments)
                      + "</attachments>")
    doc = (f"<prompt{attr_s}>" + meta_xml + extra_xml
           + f"<raw>{_cdata(raw)}</raw>" + intent_xml + cons_xml
           + acc_xml + "</prompt>")
    try:
        root = ET.fromstring(doc)
        raw_el = root.find("raw")
        if root.tag != "prompt" or raw_el is None \
                or (raw_el.text or "") != raw:
            raise PromptStructureError(
                "structured prompt failed its parse-back check")
    except ET.ParseError as e:
        raise PromptStructureError(
            f"structured prompt does not parse: {e}")
    if XML_VALIDATE:
        validate_prompt_xml(doc)
    if kind in HOOK_COUNTERS:
        HOOK_COUNTERS[kind]["structured"] += 1
    return doc


def _schemas_dir():
    # Package data (pip layout: muse_session_provider/schemas/*.xsd,
    # declared in pyproject) wins; the checkout layout keeps the
    # component-level schemas/ directory as fallback (F-7).
    pkg = Path(__file__).resolve().parent / "schemas"
    if (pkg / "prompt-1.0.xsd").exists():
        return pkg
    return Path(__file__).resolve().parents[2] / "schemas"


SCHEMAS_DIR = _schemas_dir()
_XML_SCHEMA = None


def _xml_schema():
    global _XML_SCHEMA
    if _XML_SCHEMA is None:
        try:
            from lxml import etree
            _XML_SCHEMA = etree.XMLSchema(
                etree.parse(str(SCHEMAS_DIR / "prompt-1.0.xsd")))
        except Exception as e:  # missing/unparseable schema: fail closed
            raise PromptStructureError(
                f"prompt schema unavailable at "
                f"{SCHEMAS_DIR / 'prompt-1.0.xsd'}: {e}") from e
    return _XML_SCHEMA


def _markup_declares_dtd(text):
    """Markup-aware scan (F-28): walk the document respecting
    CDATA sections, comments, PIs and quoted attribute values, so
    a <!DOCTYPE/<!ENTITY inside CDATA or a comment cannot desync
    the scan and hide a real declaration (or vice versa)."""
    i, n = 0, len(text)
    while i < n:
        if text.startswith("<![CDATA[", i):
            j = text.find("]]>", i + 9)
            i = n if j < 0 else j + 3
        elif text.startswith("<!--", i):
            j = text.find("-->", i + 4)
            i = n if j < 0 else j + 3
        elif text.startswith("<?", i):
            j = text.find("?>", i + 2)
            i = n if j < 0 else j + 2
        elif text[i] == "<":
            if re.match(r"<!\s*(DOCTYPE|ENTITY)", text[i:], re.I):
                return True
            j, quote = i + 1, ""
            while j < n:
                ch = text[j]
                if quote:
                    if ch == quote:
                        quote = ""
                elif ch in "\"'":
                    quote = ch
                elif ch == ">":
                    break
                j += 1
            i = j + 1
        else:
            i += 1
    return False


def _safe_parse(xml_text):
    """Parse untrusted XML with entities/DTD expansion disabled
    (F-15): no network, no entity resolution, DTDs rejected."""
    # F-18/F-28: regex-stripping CDATA/comments can be desynced by
    # crafted nesting and hide a real DOCTYPE; use the markup-aware
    # scan above plus a parser-level check (docinfo.doctype) after
    # parsing with DTD loading/entities disabled.
    # F-65: hard size/depth ceilings regardless of DTD tricks
    # (parameter entities, encoding variants) — parser limits alone
    # do not bound stored-payload attacks.
    _raw = str(xml_text)
    if len(_raw.encode()) > 1_000_000:
        raise PromptStructureError("XML document exceeds size ceiling")
    if _markup_declares_dtd(_raw):
        raise PromptStructureError("XML DTD/entity declarations are refused")
    from lxml import etree
    parser = etree.XMLParser(resolve_entities=False, no_network=True,
                             load_dtd=False, dtd_validation=False,
                             huge_tree=False,
                             max_depth=64)
    doc = etree.fromstring(_raw.encode(), parser=parser)
    if doc.getroottree().docinfo.doctype:
        raise PromptStructureError("XML DTD/entity declarations are refused")
    for _el in doc.iter():
        if len(list(_el.iterancestors())) > 64:
            raise PromptStructureError("XML document exceeds depth ceiling")
    return doc


def validate_prompt_xml(xml_text):
    """Validate a structured prompt against schemas/prompt-1.0.xsd
    (feature 6). Raises PromptStructureError on any violation."""
    doc = _safe_parse(xml_text)
    schema = _xml_schema()
    if not schema.validate(doc):
        raise PromptStructureError(
            f"prompt XML failed schema validation: "
            f"{schema.error_log.last_error}")
    return True


def validate_event_xml(xml_text):
    """Validate an outbound event envelope against
    schemas/event-1.0.xsd (feature 6). Used by the test suites —
    the hot path keeps its parse-back check only."""
    from lxml import etree
    try:
        schema = etree.XMLSchema(
            etree.parse(str(SCHEMAS_DIR / "event-1.0.xsd")))
    except Exception as e:  # missing/unparseable schema: fail closed
        raise PromptStructureError(
            f"event schema unavailable at "
            f"{SCHEMAS_DIR / 'event-1.0.xsd'}: {e}") from e
    doc = _safe_parse(xml_text)
    if not schema.validate(doc):
        raise PromptStructureError(
            f"event envelope failed schema validation: "
            f"{schema.error_log.last_error}")
    return True


def canonical_prompt_hash(xml_text):
    """SHA-256 over the C14N canonical form (feature 7): attribute
    order and serialisation noise cannot change a prompt's hash."""
    from lxml import etree
    doc = _safe_parse(xml_text)
    return hashlib.sha256(
        etree.tostring(doc, method="c14n")).hexdigest()


def _prompt_part(p):
    if not isinstance(p, dict):
        raise PromptStructureError("prompt part must be an object")
    name = str(p.get("name", ""))
    text = p.get("text", "")
    if not re.match(r"^[A-Za-z0-9_-]{1,60}$", name):
        raise PromptStructureError(f"bad part name: {name!r}")
    if not isinstance(text, str):
        raise PromptStructureError(f"part {name}: text must be a string")
    _xml_check_representable(text, f"part {name}")
    return f'<part name="{_xattr(name)}">{_cdata(text)}</part>'


_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")


def _attachment_ref(a):
    """An attachment by reference (feature 10): name + sha256 + size
    ride the prompt; the bytes never transit the bridge."""
    if not isinstance(a, dict):
        raise PromptStructureError("attachment must be an object")
    name = str(a.get("name", ""))
    sha = str(a.get("sha256", ""))
    size = a.get("size")
    media = str(a.get("media", ""))
    if not name or not _SHA256_RE.match(sha) \
            or not isinstance(size, int) or size < 0:
        raise PromptStructureError(
            "attachment needs name, sha256 (64 lowercase hex) and "
            "a non-negative integer size")
    el = (f'<attachment name="{_xattr(name)}" sha256="{sha}" '
          f'size="{size}"')
    if media:
        el += f' media="{_xattr(media)}"'
    return el + "/>"


_QUARANTINE_PATTERNS = [
    ("ignore-previous-instructions",
     re.compile(r"ignore (all )?(previous|prior|above) instructions", re.I)),
    ("system-role-override", re.compile(r"^\s*system\s*:", re.I | re.M)),
    ("role-reassignment", re.compile(r"you are now (a|an|the)\b", re.I)),
    ("disregard-instructions",
     re.compile(r"disregard (your|the|all) (instructions|rules)", re.I)),
    ("embedded-system-tag", re.compile(r"<\s*system\s*>", re.I)),
]


def scan_quarantine(text):
    """Directive-shaped content inside a prompt is FLAGGED, never
    silently trusted and never refused (programme addition): the structured
    document carries a <quarantine> marker naming the patterns hit,
    and the intent payload records them. The raw prompt still
    governs — the flag is evidence, not a verdict."""
    return [name for name, rx in _QUARANTINE_PATTERNS if rx.search(text)]


def _xml_field(name, value):
    if isinstance(value, bool):
        return (f'<field name="{_xattr(name)}" type="boolean">'
                f'{"true" if value else "false"}</field>')
    if isinstance(value, (int, float)):
        return f'<field name="{_xattr(name)}" type="number">{value!r}</field>'
    if value is None:
        return f'<field name="{_xattr(name)}" type="null"/>'
    if isinstance(value, dict):
        inner = "".join(_xml_field(k, value[k])
                        for k in sorted(value, key=str))
        return f'<field name="{_xattr(name)}" type="object">{inner}</field>'
    if isinstance(value, (list, tuple)):
        inner = "".join(_xml_item(v) for v in value)
        return f'<field name="{_xattr(name)}" type="array">{inner}</field>'
    return (f'<field name="{_xattr(name)}" type="string">'
            f'{_xesc(value)}</field>')


def _xml_item(value):
    if isinstance(value, bool):
        return f'<item type="boolean">{"true" if value else "false"}</item>'
    if isinstance(value, (int, float)):
        return f'<item type="number">{value!r}</item>'
    if value is None:
        return '<item type="null"/>'
    if isinstance(value, dict):
        inner = "".join(_xml_field(k, value[k])
                        for k in sorted(value, key=str))
        return f'<item type="object">{inner}</item>'
    if isinstance(value, (list, tuple)):
        inner = "".join(_xml_item(v) for v in value)
        return f'<item type="array">{inner}</item>'
    return f'<item type="string">{_xesc(value)}</item>'


def xml_event_envelope(dispatch_id, cls, author, seq, ts, payload):
    """The outbound hook: a mechanical XML rendering of one event
    payload — keys sorted, values typed, objects nested, arrays as
    items. The payload's own `xml` key is never inherited (the envelope
    is bridge-owned; a seat cannot forge it). Parse-verified before
    return; raises PromptStructureError on anything unrepresentable,
    which emit_event treats as fail-closed."""
    body = dict(payload)
    body.pop("xml", None)
    _xml_check_value(body, "event payload")
    inner = "".join(_xml_field(k, body[k]) for k in sorted(body, key=str))
    doc = (f'<event class="{_xattr(cls)}" '
           f'dispatch_id="{_xattr(dispatch_id)}" seq="{int(seq)}" '
           f'author="{_xattr(author)}" ts="{_xattr(ts)}">'
           f"{inner}</event>")
    try:
        ET.fromstring(doc)
    except ET.ParseError as e:
        raise PromptStructureError(f"event envelope does not parse: {e}")
    return doc

