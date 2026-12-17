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
import concurrent.futures
import json
import os
import re
import shlex
import subprocess
import sys

FRAME = "frame"

# engine: (library under lib/, class or None for its top-level functions,
#          spec, mistakes)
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
    "dns_level_mask_engine": (
        "services/dns_level_mask_engine.dart",
        "DnsLevelSetsBuilder",
        "dns_level_mask_engine.spec.mlw",
        {
            "readd_merges": (
                "a re-downloaded level merges with what it said before",
                "    if (_mask.isNotEmpty) {\n      _mask.updateAll((_, mask) => mask & ~_bit);\n    }\n",
                "",
                FRAME, "startLevel"),
            "top_level_refused": (
                "the highest level is refused as out of range",
                "    if (level < 1 || level > kDnsMaxLevel) {",
                "    if (level < 1 || level >= kDnsMaxLevel) {",
                "startLevel", None),
            "add_replaces_levels": (
                "a domain added at one level loses the levels it had",
                "    _mask[domain] = (_mask[domain] ?? 0) | _bit;",
                "    _mask[domain] = _bit;",
                "add", None),
            "add_before_start": (
                "a domain is added before any level is started",
                "    if (_bit == 0) throw StateError('startLevel() first');",
                "    if (_bit < 0) throw StateError('startLevel() first');",
                "add", None),
            "drop_keeps_empty": (
                "a domain no level names any more stays in the map",
                "    _mask.removeWhere((_, mask) => mask & ~bit == 0);\n",
                "",
                "dropLevel", None),
            "drop_keeps_level": (
                "a dropped level stays listed",
                "    if (!_levels.remove(level)) return;",
                "    if (!_levels.contains(level)) return;",
                FRAME, "dropLevel"),
            "bit_off_by_one": (
                "level n holds bit n, so the top level's bit leaves the mask",
                "int dnsLevelBit(int level) => 1 << (level - 1);",
                "int dnsLevelBit(int level) => 1 << level;",
                "dnsLevelBit", None),
            "off_needs_download": (
                "Off asks for a list to be downloaded (DNS-021)",
                "  if (siteLevel == null || siteLevel <= kDnsLevelOff) return false;",
                "  if (siteLevel == null || siteLevel < kDnsLevelOff) return false;",
                "dnsLevelNeedsDownload", None),
        },
    ),
    "tab_lifecycle_engine": (
        "services/tab_lifecycle_engine.dart",
        "TabLifecycleEngine",
        "tab_lifecycle_engine.spec.mlw",
        {
            "back_ignores_listing": (
                "back closes a tab for a parent that is no longer listed (TAB-007)",
                "    if (!tabs.any((t) => t.id == parentId)) return TabBackAction.ignore;\n",
                "",
                "backAtHistoryStart", None),
            "back_closes_root": (
                "back closes a root tab, leaving the site (NAV-001)",
                "    if (parentId == null) return TabBackAction.ignore;",
                "    if (parentId == null) return TabBackAction.closeAndActivateParent;",
                "backAtHistoryStart", None),
            "back_reads_child": (
                "back asks whether the active tab has a child, not a parent",
                "    if (!tabs.any((t) => t.id == parentId)) return TabBackAction.ignore;",
                "    if (!tabs.any((t) => t.parentId == activeTabId)) return TabBackAction.ignore;",
                "backAtHistoryStart", None),
            "moved_keeps_destination": (
                "a tab moved home to the site hosting it still runs as a guest (LIR-025)",
                "        final h when h == into => null,",
                "        final h when h == from => null,",
                "movedHosts", None),
            "moved_owner_runs_as_destination": (
                "a tab its own site ran runs as the destination once moved (LIR-025)",
                "      t.id: switch (t.hostSiteId ?? from) {",
                "      t.id: switch (t.hostSiteId ?? into) {",
                "movedHosts", None),
            "moved_runs_as_origin": (
                "a moved guest tab runs as the site it left, not its host",
                "        final h => h,",
                "        final h => from,",
                "movedHosts", None),
            "owner_takes_guest": (
                "an owner URL loads into a tab another site runs (LIR-018)",
                "      if (tab.hostSiteId == null && !(isForeign?.call(tab) ?? false)) {",
                "      if (!(isForeign?.call(tab) ?? false)) {",
                "ownerRunTab", "ownerRunTab"),
            "owner_takes_foreign": (
                "an owner URL loads into a tab the owner runs in another domain (LIR-034)",
                "      if (tab.hostSiteId == null && !(isForeign?.call(tab) ?? false)) {",
                "      if (tab.hostSiteId == null) {",
                "ownerRunTab", "ownerRunTab"),
            "owner_skips_ancestors": (
                "an owner URL opens a new tab though an ancestor runs as the owner (LIR-018)",
                "      id = tab.parentId;",
                "      id = null;",
                "ownerRunTab", "ownerRunTab"),
            "move_stays_on_guest": (
                "the move to the owner's tab keeps the guest tab active (LIR-018)",
                "    if (id != null) return (tabs: tabs, active: id);",
                "    if (id != null) return (tabs: tabs, active: activeTabId);",
                "ownerRunMove", "ownerRunMove"),
            "home_drops_query": (
                "a page with another query counts as home (TAB-014)",
                " &&\n        a.query == b.query;",
                ";",
                "isHomeUrl", "isHomeUrl"),
            "home_keeps_root_slash": (
                "the root path and an empty path differ as home (TAB-014)",
                "      if (p.isEmpty) return '/';",
                "      if (p.isEmpty) return p;",
                "isHomeUrl", "isHomeUrl"),
            "at_home_as_guest": (
                "a tab another site runs counts as this site's home (LIR-018)",
                "    if (tab.hostSiteId != null) return false;\n",
                "",
                "isAtHome", "isAtHome"),
            "arrival_swapped": (
                "a redirected home records the page it left as where it landed",
                "(home: home, url: landed)",
                "(home: landed, url: home)",
                "arrivalAt", "arrivalAt"),
            "arrival_on_restore": (
                "a webview that restores a back stack records its first page as home",
                "      fresh && tab.hostSiteId == null && isHomeUrl(tab.url, initUrl: initUrl)",
                "      tab.hostSiteId == null && isHomeUrl(tab.url, initUrl: initUrl)",
                "homeArrivalOf", "homeArrivalOf"),
            "wf_repeats_ids": (
                "a list holding one id twice counts as well-formed (TAB-001)",
                "if (tabs.isEmpty || byId.length != tabs.length) return false;",
                "if (tabs.isEmpty) return false;",
                "wellFormed", "wellFormed"),
            "wf_empty": (
                "an empty list counts as well-formed (TAB-001)",
                "if (tabs.isEmpty || byId.length != tabs.length) return false;",
                "if (byId.length != tabs.length) return false;",
                "wellFormed", "wellFormed"),
            "wf_follows_cycle": (
                "the walk up a parent cycle never ends (TAB-001)",
                "if (!byId.containsKey(p) || !seen.add(p)) return false;",
                "if (!byId.containsKey(p)) return false;",
                "wellFormed", "wellFormed"),
            "with_unlisted_active": (
                "a tree whose active tab is not listed counts as well-formed",
                "wellFormed(tabs) && tabs.any((t) => t.id == activeTabId);",
                "wellFormed(tabs);",
                "wellFormedWith", "wellFormedWith"),
            "kept_from_malformed": (
                "an operation that breaks a well-formed tree counts as keeping it",
                "      !wellFormed(before) || wellFormed(after);",
                "      wellFormed(before) || wellFormed(after);",
                "kept", "kept"),
            "landing_least_recent": (
                "a home landing takes the least recently used tab at home (TAB-014)",
                "t.lastActiveAt.isAfter(home.lastActiveAt)",
                "home.lastActiveAt.isAfter(t.lastActiveAt)",
                "homeLanding", "homeLanding"),
            "landing_on_active": (
                "a home landing can name the tab the site was on (TAB-014)",
                "if (t.id == activeTabId || !ownHome(t)) continue;",
                "if (!ownHome(t)) continue;",
                "homeLanding", "homeLanding"),
            "landing_as_child": (
                "a home landing's new tab hangs under the tab the site was on",
                "final fresh = SiteTab(url: initUrl);",
                "final fresh = SiteTab(url: initUrl, parentId: activeTabId);",
                "homeLanding", "homeLanding"),
            "descendants_one_level": (
                "a subtree stops at the tab's own children (TAB-015)",
                "        out.add(c);\n        walk(c.id);\n",
                "        out.add(c);\n",
                "descendants", "descendants"),
            "descendants_self": (
                "the tab itself can come back among what is under it",
                "final seen = <TabId>{id};",
                "final seen = <TabId>{};",
                "descendants", "descendants"),
            "insert_before_anchor": (
                "a duplicate lands before the tab it copies (TAB-010)",
                "var at = anchorIndex + 1;",
                "var at = anchorIndex;",
                "insertAfter", "insertAfter"),
            "child_root_first": (
                "a new root tab opens at the top of the site, not the end",
                "? [...tabs, tab]",
                "? [tab, ...tabs]",
                "insertChild", "insertChild"),
            "move_keeps_parent": (
                "a moved tab keeps its old parent (TAB-015)",
                "    moving.parentId = newParentId;\n",
                "",
                "move", "move"),
            "move_into_own_subtree": (
                "a tab moves under a tab below it, a cycle (TAB-001)",
                "(block.contains(newParentId) || !byId.containsKey(newParentId))",
                "!byId.containsKey(newParentId)",
                "move", "move"),
            "move_drops_subtree": (
                "a move loses the tabs it moves (LIR-026)",
                "final out = [...rest.take(at), ...moved, ...rest.skip(at)];",
                "final out = [...rest.take(at), ...rest.skip(at)];",
                "move", "move"),
            "reparent_to_root": (
                "Move under... makes the tab a root (LIR-026)",
                "      move(tabs, tabId: tabId, newParentId: newParentId);",
                "      move(tabs, tabId: tabId, newParentId: null);",
                "reparent", "reparent"),
            "drop_into_as_sibling": (
                "a tab dropped into a row lands beside it (TAB-015)",
                "        return move(tabs, tabId: tabId, newParentId: targetId);",
                "        return move(tabs, tabId: tabId, newParentId: target.parentId);",
                "drop", "drop"),
            "drop_after_ignores_children": (
                "a drop after a row that shows children skips them (TAB-015)",
                "        if (drop.targetExpanded) {",
                "        if (!drop.targetExpanded) {",
                "drop", "drop"),
        },
    ),
}

HERE = os.path.dirname(os.path.abspath(__file__))
# A goal Why3 splits prints "Sub-goal ... of goal m'vc.", one it does not
# (a lemma) "Goal m.": both are counted.
GOAL = re.compile(r"(?:Sub-goal .*? of goal|Goal) (\w+?)(?:'vc)?\.\nProver result is: (\w+)")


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


def prove(dart, config, app, source, cls, spec, work):
    """Compiles source, translates cls, proves it: (rejection, {method: failed
    goals}, valid goals), rejection the frame check's message or None, the
    goals counted without the writes clauses when the frame check rejects."""
    os.makedirs(work, exist_ok=True)
    lib = os.path.join(work, "engine.dart")
    with open(lib, "w") as f:
        f.write(source)
    with open(os.path.join(work, "main.dart"), "w") as f:
        f.write("// ignore: unused_import\nimport 'engine.dart';\n\nvoid main() {}\n")
    dill = os.path.join(work, "main.dill")
    r = run(dart + ["compile", "kernel", "--packages=" + app, "-o", dill,
                    os.path.join(work, "main.dart")])
    if r.returncode:
        sys.exit("why3: %s does not compile:\n%s" % (work, r.stdout + r.stderr))
    r = run(dart + ["--packages=" + config, os.path.join(HERE, "kernel2why.dart"),
                    "translate", dill, "file://" + lib, cls or "-", spec])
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


# Z3 4.8 leaves a ground goal over maps, options and bit-vectors unsolved
# once any quantified axiom sits beside it; with relevancy off it closes them.
# Relevancy off also lets a goal that needs a quantifier's witness exhaust
# memory, which Z3 as configured proves: a goal either proves is proved.
Z3_OPTIONS = "smt.relevancy=0"
# A goal is limited by Z3's steps, which do not depend on how busy the
# machine is, so a run proves what another run proves; the time limit only
# stops a prover that ignores its steps.
STEPS = "100000000"
PROVER = None
EXTRA = None


def prover_config(out):
    """The installed Z3 entry with Z3_OPTIONS, as a Why3 alternative, so the
    proof keeps the driver `why3 config detect` chose for this Z3."""
    shown = run(["why3", "config", "show"]).stdout
    for block in shown.split("[prover]")[1:]:
        block = block.split("\n[")[0]
        if re.search(r'^shortcut = "z3"$', block, re.M):
            break
    else:
        sys.exit("why3: no Z3 prover configured; run `why3 config detect`")
    block = re.sub(r'^(command(?:_steps)? = ".*?) (%f|-st)', r"\1 %s \2" % Z3_OPTIONS,
                   block, flags=re.M)
    block = re.sub(r'^shortcut = "z3"$', 'alternative = "webspace"', block, flags=re.M)
    version = re.search(r'^version = "(.*)"$', block, re.M).group(1)
    path = os.path.join(out, "why3.conf")
    with open(path, "w") as f:
        f.write("[prover]" + block.rstrip() + "\n")
    return path, ["Z3,%s,webspace" % version, "Z3,%s" % version]


RESULT = re.compile(GOAL.pattern + r"[^\n]*")
MODULE = re.compile(r"^module (\w+)", re.M)
DECL = re.compile(r"^\s*(?:let|lemma|goal)\s+(?:(?:rec|ghost|lemma|function)\s+)*(\w+)", re.M)
# The first prover gives up at LIMITS[0]; a module with a goal it left open
# is run again under the next prover's, so a goal either proves is proved.
LIMITS = [["-s", STEPS, "-t", "120", "-m", "1000"],
          ["-s", STEPS, "-t", "120", "-m", "4000"]]


def why3(mlw):
    """Why3's output for the first prover, each goal it leaves open given
    as proved where a later prover proves it."""
    with open(mlw) as f:
        text = f.read()
    starts = [(m.start(), m.group(1)) for m in MODULE.finditer(text)]
    home = {}
    for d in DECL.finditer(text):
        home[d.group(1)] = [name for start, name in starts if start <= d.start()][-1]

    def prove(prover, limits, modules=()):
        cmd = ["why3", "--extra-config", EXTRA, "prove", "-L", HERE, "-P", prover]
        cmd += limits + ["-a", "split_vc", mlw]
        for m in modules:
            cmd += ["-T", m]
        r = run(cmd)
        return r.stdout + r.stderr

    out = prove(PROVER[0], LIMITS[0])
    for prover, limits in zip(PROVER[1:], LIMITS[1:]):
        found = RESULT.findall(out)
        open_ = sorted({home[goal] for goal, r in found if r != "Valid"})
        if not open_:
            break
        again = {}
        for goal, r in RESULT.findall(prove(prover, limits, open_)):
            again.setdefault(home[goal], []).append(r)
        seen = {}

        def merged(m):
            module = home[m.group(1)]
            if module not in again:
                return m.group(0)
            k = seen[module] = seen.get(module, -1) + 1
            if m.group(2) != "Valid" and again[module][k] == "Valid":
                head = m.group(0)[:m.group(0).index("Prover result is: ")]
                return head + "Prover result is: Valid (%s)" % prover
            return m.group(0)
        for module in open_:
            ours = [r for goal, r in found if home[goal] == module]
            if len(ours) != len(again.get(module, [])):
                sys.exit("why3: %s splits %s into %d goals for one prover and %d "
                         "for another" % (mlw, module, len(ours),
                                          len(again.get(module, []))))
        out = RESULT.sub(merged, out)
    return out


def coverage(dart, config, app, root, work):
    """Methods of the pure engines' classes the translator takes, as
    `kernel2why.dart coverage` counts them: every lib/services/*_engine.dart
    plain Dart compiles, with what it imports from lib/services."""
    services = os.path.join(root, "lib", "services")
    os.makedirs(work, exist_ok=True)

    def compiles(name):
        one = os.path.join(work, name[:-len(".dart")])
        os.makedirs(one, exist_ok=True)
        main_dart = os.path.join(one, "main.dart")
        with open(main_dart, "w") as f:
            f.write("// ignore: unused_import\nimport 'package:webspace/services/%s';"
                    "\n\nvoid main() {}\n" % name)
        return not run(dart + ["compile", "kernel", "--packages=" + app, "-o",
                               os.path.join(one, "main.dill"), main_dart]).returncode

    names = sorted(n for n in os.listdir(services) if n.endswith("_engine.dart"))
    with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
        engines = ["package:webspace/services/" + n
                   for n, ok in zip(names, pool.map(compiles, names)) if ok]
    main_dart = os.path.join(work, "main.dart")
    with open(main_dart, "w") as f:
        f.write("".join("// ignore: unused_import\nimport '%s';\n" % u for u in engines)
                + "\nvoid main() {}\n")
    dill = os.path.join(work, "main.dill")
    r = run(dart + ["compile", "kernel", "--packages=" + app, "-o", dill, main_dart])
    if r.returncode:
        sys.exit("why3: the pure engines do not compile together:\n%s" % (r.stdout + r.stderr))
    r = run(dart + ["--packages=" + config, os.path.join(HERE, "kernel2why.dart"),
                    "coverage", dill, "package:webspace/services/"])
    if r.returncode:
        sys.exit("why3: coverage failed:\n%s" % (r.stdout + r.stderr))
    with open(os.path.join(work, "coverage.txt"), "w") as f:
        f.write(r.stdout)
    m = re.search(r"methods translated: (\d+) / (\d+)", r.stdout)
    return len(engines), int(m.group(1)), int(m.group(2))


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
    global EXTRA, PROVER
    EXTRA, PROVER = prover_config(a.out)
    app = os.path.join(a.root, ".dart_tool", "package_config.json")
    proved = caught = 0
    out = why3(os.path.join(HERE, "dart.mlw"))
    library = [r for _, r in RESULT.findall(out)]
    if not library or any(r != "Valid" for r in library):
        sys.exit("FAIL dart.mlw: %s" % out[-2000:])
    print("  OK   dart.mlw: %d goals proved" % len(library))
    proved += len(library)
    for engine, (path, cls, spec, mistakes) in ENGINES.items():
        with open(os.path.join(a.root, "lib", path)) as f:
            original = f.read()
        spec = os.path.join(HERE, spec)
        rejection, failed, valid = prove(
            dart, config, app, original, cls, spec,
            os.path.join(a.out, engine, "original"))
        if rejection or failed or not valid:
            sys.exit("FAIL %s: %s" % (engine, rejection or failed or "no goal proved"))
        print("  OK   %s: %d goals proved" % (engine, valid))
        proved += valid
        for name, (_, old, _, _, _) in mistakes.items():
            if original.count(old) != 1:
                sys.exit("why3: mistake %s.%s no longer applies: its text is "
                         "not in lib/%s once" % (engine, name, path))

        def planted(item):
            name, (_, old, new, _, _) = item
            return prove(dart, config, app, original.replace(old, new), cls, spec,
                         os.path.join(a.out, engine, name))

        with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
            outcomes = list(pool.map(planted, mistakes.items()))
        for (name, (breaks, _, _, rejects, fails)), (rejection, failed, _) in zip(
                mistakes.items(), outcomes):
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
    engines, translated, methods = coverage(dart, config, app, a.root,
                                            os.path.join(a.out, "coverage"))
    print("  translator takes %d of %d methods across %d pure engines (%s)" % (
        translated, methods, engines, os.path.join(a.out, "coverage", "coverage.txt")))
    print("WHY3 proved=%d caught=%d translated=%d" % (proved, caught, translated))


main()
