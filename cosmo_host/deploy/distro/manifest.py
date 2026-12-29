#!/usr/bin/env python3
"""The Cosmo distro pipeline tool (BW3): one tool, three modes.

  render   definition.json -> a build directory holding a generated
           mkosi.conf plus the overlay tree (mkosi.extra/) assembled from
           definition/files/, the rendered sysusers.d entries and the
           service-enable symlinks. The mkosi configuration is generated
           from the definition, never hand-maintained.
  measure  a built rootfs tree -> a measured manifest in the distro
           judge's entry shape: one entry per regular file
           {"path", "bytes", "sha256"}, paths relative to the root,
           strictly increasing.
  judge    a definition manifest vs a measured manifest, judged by a
           distro port binary over stdio in the framed protocol
           (4-byte big-endian length + JSON): the manifests are chunked
           into 512-entry chunks, each pair is sent as a CHUNK event,
           and the collected chunk digests are sealed with a SEAL event.
           Prints each verdict and the final image digest.

Pipeline tooling in Python mirrors the estate's existing tooling idiom;
the superlean law governs the host proper, not build tooling.
"""

import argparse
import hashlib
import json
import os
import shutil
import struct
import subprocess
import sys

CHUNK_SIZE = 512
MAX_FRAME = 4_194_304


# ---------------------------------------------------------------- render

def render(definition_path, build_dir):
    with open(definition_path, "r", encoding="utf-8") as fh:
        definition = json.load(fh)

    if os.path.isdir(build_dir):
        shutil.rmtree(build_dir)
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
        digests = []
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
            digests.append(reply["sha256"])
        reply = port.request({
            "machine": "image",
            "event": "SEAL",
            "definition": digests,
            "measured": digests,
        })
        print("SEAL: {}".format(json.dumps(reply, sort_keys=True)))
        if reply.get("verdict") != "verified":
            print("judge: seal failed (reason: {})".format(reply.get("reason")))
            return False, None
        print("judge: verified; entries={} chunks={} image digest={}".format(
            len(def_entries), pairs, reply["sha256"]))
        return True, reply["sha256"]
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
