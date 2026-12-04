"""The key of what verify.sh --resume keeps.

A kept stage (the printed model, a schedule shard) is reused only while this
key is the one it was made under, so the key reads every input a stage could
read: each tracked or untracked, unignored file's path and bytes; every
environment variable under ENV_PREFIXES, which bound the schedules and the
walks, less the few in HOW that say only how the run is carried out; and the
toolchain's own account of its version. It reads more than any
one stage needs, which costs a rerun, never a stale result.

A schedule shard runs one Dart test, which reads less: with --dart ENTRY the
key reads only the files that test can: the Dart sources ENTRY reaches by
import, export and part (its own package's, from lib/ and test/, and every
test/flutter_test_config.dart above it), each file under lib/, test/ or
assets/ that is not Dart (the asset bundle, fixtures), the pubspec and its
lock, and every file one of those sources names by a quoted path relative to
the root, or that lies under a directory one names (a test reading
'formal/activation.tla'). A path built at run time from no literal naming it
is not seen. Editing a script, a document, a TLA+ module the test does not
name, or a Dart file it never imports then keeps every shard.

usage: input_key.py ROOT [--tool TEXT] [--dart] [--plant PREFIX]
  --tool TEXT     what the toolchain says of itself (`flutter --version`)
  --dart ENTRY    only the files the Dart test ENTRY can read
  --plant PREFIX  leaves out the files and variables under PREFIX: a key that
                  misses an input, which the gate test must catch; with
                  --dart, `literals` leaves out the files Dart names by path
                  and `imports` the sources the test reaches by import
"""
import argparse
import hashlib
import os
import re
import subprocess
import sys

ENV_PREFIXES = ("SCHEDULE_", "WALK_", "FORMAL_")

# Variables under ENV_PREFIXES that say how a run is carried out, never what it
# checks, so a stop resumed under other values keeps what it made. A shard's
# stamp names the split it was cut for, so a split FORMAL_SLOTS changes is
# redone by that stamp, not by the key.
HOW = {
    "FORMAL_SLOTS": "cores the TLC pool and the schedule split use",
    "FORMAL_PARALLEL": "how many schedule shards run at once",
    "FORMAL_CACHE": "where the TLC and replay memos live",
    "FORMAL_PROGRESS_SECONDS": "how often a running check prints its progress",
    "FORMAL_CHECKPOINT_MINUTES": "how often a TLC run checkpoints, so a restart resumes it",
    "FORMAL_SCHEDULE_SHARDS": "how many pieces the schedules are cut into, each kept as it ends",
}


def files(root):
    listed = subprocess.run(
        ["git", "-C", root, "ls-files", "-z", "-co", "--exclude-standard"],
        check=True, capture_output=True).stdout
    return sorted({p.decode() for p in listed.split(b"\0") if p})


PACKAGE = "webspace"
TREES = ("lib/", "test/", "assets/")
MANIFESTS = ("pubspec.yaml", "pubspec.lock", ".fvmrc")
DIRECTIVE = re.compile(r"^(?:import|export|part)\b[^;]*;", re.M)
URI = re.compile(r"""['"]([^'"]+)['"]""")
QUOTED = re.compile(r"""['"]([A-Za-z0-9_.][A-Za-z0-9_./-]*)['"]""")


def reached(root, entry, *, plant=None):
    """The Dart sources [entry] compiles with: its import closure within the
    package, and each flutter_test_config.dart in a directory above it."""
    todo = [entry]
    parts = entry.split("/")
    todo += ["/".join(parts[:i] + ["flutter_test_config.dart"])
             for i in range(1, len(parts))]
    seen = set()
    while todo:
        name = os.path.normpath(todo.pop())
        if name in seen or not os.path.isfile(os.path.join(root, name)):
            continue
        seen.add(name)
        with open(os.path.join(root, name), errors="replace") as f:
            text = f.read()
        for directive in DIRECTIVE.findall(text) if plant != "imports" else []:
            for uri in URI.findall(directive):
                if uri.startswith("package:%s/" % PACKAGE):
                    todo.append("lib/" + uri[len("package:%s/" % PACKAGE):])
                elif ":" not in uri:
                    todo.append(os.path.join(os.path.dirname(name), uri))
    return seen


def dart_reads(root, names, entry, *, plant=None):
    """The files of [names] the Dart test [entry] can read."""
    sources = reached(root, entry, plant=plant)
    named = set()
    if plant != "literals":
        for name in sources:
            with open(os.path.join(root, name), errors="replace") as f:
                named.update(m.rstrip("/") for m in QUOTED.findall(f.read()))

    def read(name):
        if name in sources or name in MANIFESTS:
            return True
        if name.startswith(TREES) and not name.endswith(".dart"):
            return True
        parts = name.split("/")
        return any("/".join(parts[:i]) in named for i in range(1, len(parts) + 1))

    return [n for n in names if read(n)]


def key(root, *, tool="", dart=None, plant=None):
    digest = hashlib.sha256()
    digest.update(f"tool\0{len(tool)}\0{tool}".encode())
    for name in sorted(os.environ):
        if name in HOW:
            continue
        if name.startswith(ENV_PREFIXES) and not (plant and name.startswith(plant)):
            digest.update(f"env\0{name}\0{os.environ[name]}\0".encode())
    names = [n for n in files(root) if os.path.isfile(os.path.join(root, n))]
    if dart:
        digest.update(f"dart\0{dart}\0".encode())
        names = dart_reads(root, names, dart, plant=plant)
    for name in names:
        if plant is not None and name.startswith(plant):
            continue
        full = os.path.join(root, name)
        if not os.path.isfile(full):
            continue
        with open(full, "rb") as f:
            body = f.read()
        digest.update(f"{name}\0{len(body)}\0".encode())
        digest.update(body)
    return digest.hexdigest()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("root")
    parser.add_argument("--tool", default="")
    parser.add_argument("--dart")
    parser.add_argument("--plant")
    args = parser.parse_args()
    print(key(args.root, tool=args.tool, dart=args.dart, plant=args.plant))


if __name__ == "__main__":
    sys.exit(main())
