"""Proves each engine in ENGINES from the Kernel its Dart source compiles to,
then plants each of its mistakes in a copy of the source and requires the
proof to fail where the mistake names.

Dart -> Kernel (dart compile kernel) -> WhyML (kernel2why.dart, with the
engine's contracts from <engine>.spec.mlw) -> Z3 (why3 prove).

A mistake is caught by the frame check (a `writes` clause the code no longer
matches, which Why3 rejects before proving) or by a failed goal of a method.
Each names both: what rejects it as written, and which method's goal fails
once the `writes` clauses are taken out, so the contracts are held to catch
it apart from the frame.

usage: check.py --root <repo> --sdk <dart sdk source> --out <dir> --dart <cmd>
"""
import argparse
import json
import os
import re
import shlex
import subprocess
import sys

FRAME = "frame"

# engine: (library under lib/, class, spec, mistakes)
# mistake: name -> (what it breaks, old text, new text,
#                   what rejects it as written, the method whose goal fails
#                   without the writes clauses or None)
ENGINES = {
    "surface_repaint_engine": (
        "services/surface_repaint_engine.dart",
        "SurfaceRepaintEngine",
        "surface_repaint_engine.spec.mlw",
        {
            "tick_keeps_owed": (
                "a tick no longer pays the owed repaint (BUG-001)",
                "    _owed = false;\n    return RepaintTick(inset: _inset, done: false);",
                "    return RepaintTick(inset: _inset, done: false);",
                FRAME, "tick"),
            "settle_closes_window": (
                "a settled load closes the commit window (PAUSE-027)",
                "    if (!_commitPending) return false;\n    attach();",
                "    if (!_commitPending) return false;\n    _commitPending = false;\n    attach();",
                FRAME, "noteLoadSettled"),
            "done_keeps_inset": (
                "the last tick leaves the inset on screen",
                "      _looping = false;\n      _inset = false;\n      return const RepaintTick(inset: false, done: true);",
                "      _looping = false;\n      return RepaintTick(inset: _inset, done: true);",
                "tick", "tick"),
            "no_refill_when_looping": (
                "a coalesced request no longer refills the budget",
                "    _ticksRemaining = ticksPerRequest;\n    if (_looping) return false;",
                "    if (_looping) return false;\n    _ticksRemaining = ticksPerRequest;",
                "request", "request"),
            "request_always_starts": (
                "every request starts a loop",
                "    if (_looping) return false;\n    _looping = true;\n    return true;",
                "    _looping = true;\n    return true;",
                "request", "request"),
            "abort_keeps_budget": (
                "abort leaves budget behind with the loop stopped",
                "  void abort() {\n    _ticksRemaining = 0;\n",
                "  void abort() {\n",
                FRAME, "abort"),
            "request_touches_owed": (
                "request also clears owed, outside its frame",
                "    _ticksRemaining = ticksPerRequest;\n    if (_looping) return false;",
                "    _ticksRemaining = ticksPerRequest;\n    _owed = false;\n    if (_looping) return false;",
                FRAME, None),
        },
    ),
}

HERE = os.path.dirname(os.path.abspath(__file__))
GOAL = re.compile(r"Sub-goal .*? of goal (\w+)'vc\.\nProver result is: (\w+)")


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def package_config(root, sdk, out):
    """The translator's packages: kernel at the SDK tag of the Dart that
    compiles the engines, and the rest as the app resolved them."""
    with open(os.path.join(root, ".dart_tool", "package_config.json")) as f:
        app = json.load(f)
    pkgs = [p for p in app["packages"]
            if p["name"] not in ("kernel", "_fe_analyzer_shared", "webspace")]
    for name in ("kernel", "_fe_analyzer_shared"):
        pkgs.append({"name": name,
                     "rootUri": "file://" + os.path.join(sdk, "pkg", name),
                     "packageUri": "lib/", "languageVersion": "3.9"})
    for p in pkgs:
        if not p["rootUri"].startswith("file:"):
            p["rootUri"] = "file://" + os.path.normpath(
                os.path.join(root, ".dart_tool", p["rootUri"]))
    path = os.path.join(out, "package_config.json")
    with open(path, "w") as f:
        json.dump({"configVersion": 2, "packages": pkgs}, f, indent=1)
    return path


def prove(dart, config, source, cls, spec, work):
    """Compiles source, translates cls, proves it: (rejection, {method: failed
    goals}, valid goals), rejection the frame check's message or None, the
    goals counted without the writes clauses when the frame check rejects."""
    os.makedirs(work, exist_ok=True)
    lib = os.path.join(work, "engine.dart")
    with open(lib, "w") as f:
        f.write(source)
    with open(os.path.join(work, "main.dart"), "w") as f:
        f.write("import 'engine.dart';\n\nvoid main() {\n  %s();\n}\n" % cls)
    dill = os.path.join(work, "main.dill")
    r = run(dart + ["compile", "kernel", "-o", dill, os.path.join(work, "main.dart")])
    if r.returncode:
        sys.exit("why3: %s does not compile:\n%s" % (work, r.stdout + r.stderr))
    r = run(dart + ["--packages=" + config, os.path.join(HERE, "kernel2why.dart"),
                    "translate", dill, "file://" + lib, cls, spec])
    if r.returncode:
        sys.exit("why3: kernel2why failed on %s:\n%s" % (work, r.stdout + r.stderr))
    mlw = os.path.join(work, "engine.mlw")
    with open(mlw, "w") as f:
        f.write(r.stdout)
    out = why3(mlw)
    rejection = None
    if "Prover result" not in out:
        rejection = (out.strip().splitlines() or ["no output"])[-1]
        stripped = re.sub(r"^\s*writes\s*\{[^}]*\}\s*$", "", r.stdout, flags=re.M)
        mlw = os.path.join(work, "engine_nowrites.mlw")
        with open(mlw, "w") as f:
            f.write(stripped)
        out = why3(mlw)
        if "Prover result" not in out:
            sys.exit("why3: %s does not type-check without its writes "
                     "clauses:\n%s" % (work, out))
    failed, valid = {}, 0
    for method, result in GOAL.findall(out):
        if result == "Valid":
            valid += 1
        else:
            failed.setdefault(method, []).append(result)
    return rejection, failed, valid


def why3(mlw):
    r = run(["why3", "prove", "-P", "z3", "-t", "10", "-a", "split_vc", mlw])
    return r.stdout + r.stderr


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--root", required=True)
    p.add_argument("--sdk", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--dart", required=True)
    a = p.parse_args()
    dart = shlex.split(a.dart)
    a.out = os.path.abspath(a.out)
    os.makedirs(a.out, exist_ok=True)
    config = package_config(a.root, a.sdk, a.out)
    proved = caught = 0
    for engine, (path, cls, spec, mistakes) in ENGINES.items():
        with open(os.path.join(a.root, "lib", path)) as f:
            original = f.read()
        spec = os.path.join(HERE, spec)
        rejection, failed, valid = prove(
            dart, config, original, cls, spec, os.path.join(a.out, engine, "original"))
        if rejection or failed or not valid:
            sys.exit("FAIL %s: %s" % (engine, rejection or failed or "no goal proved"))
        print("  OK   %s: %d goals proved" % (engine, valid))
        proved += valid
        for name, (breaks, old, new, rejects, fails) in mistakes.items():
            if original.count(old) != 1:
                sys.exit("why3: mistake %s.%s no longer applies: its text is "
                         "not in lib/%s once" % (engine, name, path))
            rejection, failed, _ = prove(
                dart, config, original.replace(old, new), cls, spec,
                os.path.join(a.out, engine, name))
            as_written = FRAME if rejection else ",".join(sorted(failed)) or None
            without = ",".join(sorted(failed)) or None
            if as_written != rejects or (rejection and without != fails):
                sys.exit("FAIL %s.%s (%s): rejected by %s, without writes %s; "
                         "named %s, without writes %s"
                         % (engine, name, breaks, as_written,
                            without if rejection else "-", rejects,
                            fails if rejects == FRAME else "-"))
            print("  OK   %s.%s caught by %s%s" % (
                engine, name, rejects,
                "" if rejects != FRAME else
                ", then %s" % (fails or "no contract (a frame mistake alone)")))
            caught += 1
    print("WHY3 proved=%d caught=%d" % (proved, caught))


main()
