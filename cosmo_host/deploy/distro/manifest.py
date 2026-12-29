#!/usr/bin/env python3
"""The Cosmo distro pipeline tool (BW3): one tool, three modes.

  render   definition.json -> a build directory holding a generated
           mkosi.conf plus the overlay tree (mkosi.extra/) assembled from
           definition/files/, the rendered sysusers.d entries and the
           service-enable symlinks. The mkosi configuration is generated
           from the definition, never hand-maintained. The definition
           is validated before anything is rendered: every field that
           is interpolated into a generated file must match its shape,
           so a definition cannot inject lines into sysusers.d or
           mkosi.conf, and a service name cannot traverse out of the
           wants directory.
  measure  a built rootfs tree -> a measured manifest in the distro
           judge's entry shape: one entry per regular file
           {"path", "bytes", "sha256"}, paths relative to the root,
           strictly increasing. (The seal covers regular-file content
           only — symlinks and modes are outside the BW1 entry shape;
           that boundary is recorded in BW3-DESIGN.md.)
  judge    a definition manifest vs a measured manifest, judged by a
           distro port binary over stdio in the framed protocol
           (4-byte big-endian length + JSON): each definition chunk is
           admitted against the measured chunk (CHUNK), each measured
           chunk is also chunked against itself so the measured
           chunk-digest list is derived from the measured manifest
           alone, and the two independently derived digest lists are
           sealed (SEAL). Prints each verdict and the final image
           digest.

Pipeline tooling in Python mirrors the estate's existing tooling idiom;
the superlean law governs the host proper, not build tooling.
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import sys

CHUNK_SIZE = 512
MAX_FRAME = 4_194_304

TOKEN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.+_:-]*$")
USER_NAME = re.compile(r"^[a-z_][a-z0-9_-]*$")
SERVICE_NAME = re.compile(r"^[A-Za-z0-9_@.+:-]+$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")

# render() deletes its build directory before recreating it; only these
# roots may ever be named as a build directory.
BUILD_DIR_ROOTS = ("/data/administrator/scratch/", "/tmp/")


def fail(message):
    raise ValueError(message)


def check_token(value, what):
    if not isinstance(value, str) or not TOKEN.match(value):
        fail("definition: {} {!r} is not a plain token".format(what, value))


def check_text(value, what):
    """A field that lands inside a quoted generated line: no quote, no
    control characters, no newline — nothing that can break out."""
    if not isinstance(value, str) or not value:
        fail("definition: {} must be a non-empty string".format(what))
    if any(ord(ch) < 0x20 or ch == '"' for ch in value):
        fail("definition: {} {!r} contains a forbidden character".format(what, value))


def check_abspath(value, what):
    if not isinstance(value, str) or not value.startswith("/"):
        fail("definition: {} {!r} is not an absolute path".format(what, value))
    check_text(value, what)
    if any(ch.isspace() for ch in value):
        fail("definition: {} {!r} contains whitespace".format(what, value))


def validate_definition(definition):
    check_token(definition.get("name"), "name")
    check_token(definition.get("base"), "base")
    check_token(definition.get("release"), "release")
    check_token(definition.get("architecture"), "architecture")
    check_token(definition.get("kernel"), "kernel")
    check_abspath(definition.get("entry"), "entry")
    for package in definition.get("packages", []):
        check_token(package, "package")
    for user in definition.get("users", []):
        name = user.get("name")
        if not isinstance(name, str) or not USER_NAME.match(name):
            fail("definition: user name {!r} is not a valid user name".format(name))
        check_text(user.get("gecos", name), "user gecos")
        check_abspath(user.get("home", "/home/" + name), "user home")
        check_abspath(user.get("shell", "/bin/bash"), "user shell")
    for service in definition.get("services", []):
        if not isinstance(service, str) or not SERVICE_NAME.match(service) \
                or ".." in service or "/" in service:
            fail("definition: service name {!r} is not a plain unit name".format(service))
    pin = definition.get("executor_sha256")
    if pin is not None and not (isinstance(pin, str) and HEX64.match(pin)):
        fail("definition: executor_sha256 is not a sha256 hex digest")


# ---------------------------------------------------------------- render

def render(definition_path, build_dir):
    with open(definition_path, "r", encoding="utf-8") as fh:
        definition = json.load(fh)
    validate_definition(definition)

    resolved = os.path.realpath(build_dir)
    if os.path.islink(build_dir) or not any(
            resolved.startswith(root) for root in BUILD_DIR_ROOTS):
        fail("render: build dir {!r} is not under an allowed root {}".format(
            build_dir, BUILD_DIR_ROOTS))
    if os.path.isdir(resolved):
        shutil.rmtree(resolved)
    build_dir = resolved
    extra = os.path.join(build_dir, "mkosi.extra")
    os.makedirs(extra)

    # The overlay: definition/files/ copied verbatim, then the rendered
    # sysusers entries and service-enable symlinks join it.
    files_dir = os.path.join(os.path.dirname(os.path.abspath(definition_path)), "files")
    if os.path.isdir(files_dir):
        shutil.copytree(files_dir, extra, dirs_exist_ok=True, symlinks=True)

    users = definition.get("users", [])
    if users:
        sysusers_dir = os.path.join(extra, "usr", "lib", "sysusers.d")
        os.makedirs(sysusers_dir, exist_ok=True)
        lines = ["# Rendered from definition.json by manifest.py render. Do not edit."]
        for user in users:
            lines.append(
                'u {name} - "{gecos}" {home} {shell}'.format(
                    name=user["name"],
                    gecos=user.get("gecos", user["name"]),
                    home=user.get("home", "/home/" + user["name"]),
                    shell=user.get("shell", "/bin/bash"),
                )
            )
        with open(os.path.join(sysusers_dir, "cosmo-distro.conf"), "w", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")

    # Services are declared in the definition and rendered as unit-enable
    # symlinks. Recorded honestly (BW3 design): in the guest shape the
    # runtime entry is the executor; these symlinks are for the
    # appliance-shaped future, not a claim that systemd boots in the guest.
    wants_dir = os.path.join(extra, "etc", "systemd", "system", "multi-user.target.wants")
    for service in definition.get("services", []):
        os.makedirs(wants_dir, exist_ok=True)
        link = os.path.join(wants_dir, service + ".service")
        if os.path.lexists(link):
            os.unlink(link)
        os.symlink("/usr/lib/systemd/system/" + service + ".service", link)

    conf = [
        "# Generated from definition.json by manifest.py render. Do not edit.",
        "[Distribution]",
        "Distribution=" + definition["base"],
        "Release=" + definition["release"],
        "Architecture=" + definition["architecture"],
        "",
        "[Content]",
        "Packages=" + " ".join(definition["packages"]),
        "",
        "[Output]",
        "Format=directory",
        "Output=" + definition["name"],
        "",
    ]
    with open(os.path.join(build_dir, "mkosi.conf"), "w", encoding="utf-8") as fh:
        fh.write("\n".join(conf))
    print("rendered {} ({} packages, {} users, {} services) into {}".format(
        definition["name"], len(definition["packages"]), len(users),
        len(definition.get("services", [])), build_dir))


# ---------------------------------------------------------------- measure

def measure(root):
    entries = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in filenames:
            full = os.path.join(dirpath, name)
            if os.path.islink(full) or not os.path.isfile(full):
                continue
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            digest = hashlib.sha256()
            size = 0
            with open(full, "rb") as fh:
                while True:
                    block = fh.read(1024 * 1024)
                    if not block:
                        break
                    size += len(block)
                    digest.update(block)
            entries.append({"path": rel, "bytes": size, "sha256": digest.hexdigest()})
    entries.sort(key=lambda entry: entry["path"].encode("utf-8"))
    return entries


# ---------------------------------------------------------------- judge

def frame(payload):
    return struct.pack(">I", len(payload)) + payload


def read_exact(stream, count):
    data = b""
    while len(data) < count:
        block = stream.read(count - len(data))
        if not block:
            raise EOFError("the port closed the stream")
        data += block
    return data


class Port:
    """One distro port binary over stdio, framed protocol."""

    def __init__(self, binary):
        self.proc = subprocess.Popen(
            [binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def request(self, body):
        payload = json.dumps(body, separators=(",", ":")).encode("utf-8")
        if len(payload) > MAX_FRAME:
            raise ValueError("request frame too large: {} bytes".format(len(payload)))
        self.proc.stdin.write(frame(payload))
        self.proc.stdin.flush()
        (length,) = struct.unpack(">I", read_exact(self.proc.stdout, 4))
        if length <= 0 or length > MAX_FRAME:
            raise ValueError("port reply frame length {} out of bounds".format(length))
        reply = read_exact(self.proc.stdout, length)
        return json.loads(reply.decode("utf-8"))

    def close(self):
        try:
            self.proc.stdin.close()
            self.proc.wait(timeout=30)
        except Exception:
            self.proc.kill()


def chunked(entries, size=CHUNK_SIZE):
    return [entries[i:i + size] for i in range(0, len(entries), size)] or [[]]


def chunk_digest(port, name, entries):
    """One CHUNK of a manifest against itself: returns the chunk digest,
    or None when the port does not verify it."""
    reply = port.request({
        "machine": "image",
        "event": "CHUNK",
        "definition": {"name": name, "entries": entries},
        "measured": {"entries": entries},
    })
    if reply.get("verdict") != "verified":
        return None
    digest = reply.get("sha256")
    if not (isinstance(digest, str) and HEX64.match(digest)):
        return None
    return digest


def judge(port_binary, definition, measured):
    """Returns (ok, image_digest_or_None). Prints every verdict."""
    name = definition.get("name")
    def_entries = definition["entries"]
    mea_entries = measured["entries"]
    def_chunks = chunked(def_entries)
    mea_chunks = chunked(mea_entries)
    pairs = max(len(def_chunks), len(mea_chunks))
    port = Port(port_binary)
    try:
        # Pass 1 — admission: each definition chunk against the measured
        # chunk at the same position; a mismatch fails here with the
        # port's named reason. The reply digest is the definition
        # chunk's digest.
        def_digests = []
        for index in range(pairs):
            d_chunk = def_chunks[index] if index < len(def_chunks) else []
            m_chunk = mea_chunks[index] if index < len(mea_chunks) else []
            reply = port.request({
                "machine": "image",
                "event": "CHUNK",
                "definition": {"name": name, "entries": d_chunk},
                "measured": {"entries": m_chunk},
            })
            print("CHUNK {}/{}: {}".format(index + 1, pairs, json.dumps(reply, sort_keys=True)))
            if reply.get("verdict") != "verified":
                print("judge: failed at chunk {} (reason: {})".format(
                    index + 1, reply.get("reason")))
                return False, None
            digest = reply.get("sha256")
            if not (isinstance(digest, str) and HEX64.match(digest)):
                print("judge: chunk {} verified without a usable digest".format(index + 1))
                return False, None
            def_digests.append(digest)
        # Pass 2 — the measured digest list, derived from the measured
        # manifest alone (each measured chunk chunked against itself),
        # so the SEAL compares two independently derived lists.
        mea_digests = []
        for index, m_chunk in enumerate(mea_chunks):
            digest = chunk_digest(port, name, m_chunk)
            if digest is None:
                print("judge: measured chunk {} did not verify against itself".format(index + 1))
                return False, None
            mea_digests.append(digest)
        reply = port.request({
            "machine": "image",
            "event": "SEAL",
            "definition": def_digests,
            "measured": mea_digests,
        })
        print("SEAL: {}".format(json.dumps(reply, sort_keys=True)))
        if reply.get("verdict") != "verified":
            print("judge: seal failed (reason: {})".format(reply.get("reason")))
            return False, None
        digest = reply.get("sha256")
        if not (isinstance(digest, str) and HEX64.match(digest)):
            print("judge: seal verified without a usable digest")
            return False, None
        print("judge: verified; entries={} chunks={} image digest={}".format(
            len(def_entries), pairs, digest))
        return True, digest
    finally:
        port.close()


# ---------------------------------------------------------------- main

def load_manifest(path):
    with open(path, "r", encoding="utf-8") as fh:
        doc = json.load(fh)
    if "entries" not in doc:
        raise ValueError("{}: no entries member".format(path))
    return doc


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="mode", required=True)

    p_render = sub.add_parser("render")
    p_render.add_argument("definition")
    p_render.add_argument("build_dir")

    p_measure = sub.add_parser("measure")
    p_measure.add_argument("root")
    p_measure.add_argument("out")
    p_measure.add_argument("--name", default=None)

    p_judge = sub.add_parser("judge")
    p_judge.add_argument("--port", required=True)
    p_judge.add_argument("--definition", required=True)
    p_judge.add_argument("--measured", required=True)

    args = parser.parse_args(argv)

    if args.mode == "render":
        render(args.definition, args.build_dir)
        return 0
    if args.mode == "measure":
        entries = measure(args.root)
        doc = {"entries": entries}
        if args.name:
            doc = {"name": args.name, "entries": entries}
        with open(args.out, "w", encoding="utf-8") as fh:
            json.dump(doc, fh, indent=1)
            fh.write("\n")
        print("measured {} entries from {} into {}".format(len(entries), args.root, args.out))
        return 0
    if args.mode == "judge":
        definition = load_manifest(args.definition)
        measured = load_manifest(args.measured)
        ok, _digest = judge(args.port, definition, measured)
        return 0 if ok else 1
    return 2


if __name__ == "__main__":
    sys.exit(main())
