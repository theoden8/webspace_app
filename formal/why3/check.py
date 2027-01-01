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

A proof is remembered in --cache by what it rests on: a module's text and
the texts of the modules it uses, the library dart.mlw and the provers as
configured. A module whose every goal proved, and a planted mistake's
outcome, are not proved again while those hold.

usage: check.py --root <repo> --sdk <dart sdk source> --out <dir> --dart <cmd>
                --cache <dir>
"""
import argparse
import concurrent.futures
import glob
import hashlib
import json
import os
import re
import resource
import shlex
import shutil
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
                "return 1 << (level - 1);",
                "return 1 << level;",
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
                FRAME, "move"),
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
            "tree_order_revisits": (
                "a tab two parents reach is shown twice",
                "      if (!visited.add(t.id)) return;",
                "      visited.add(t.id);",
                "treeOrder", None),
            "tree_order_drops_unreached": (
                "a tab no root reaches vanishes from the list",
                "      if (!visited.contains(t.id)) out.add(TabRow(t, depth: 0));",
                "      if (!visited.contains(t.id)) {}",
                "treeOrder", None),
            "tree_order_flat": (
                "a child is shown at its parent's depth",
                "        walk(c, depth: depth + 1);",
                "        walk(c, depth: depth);",
                "treeOrder", None),
            "close_orphans_children": (
                "a closed tab's children lose their parent instead of taking its own",
                "        t.parentId = parent;",
                "        t.parentId = null;",
                "close", None),
            "close_activates_oldest": (
                "the least recently used survivor becomes active",
                "        ..sort((a, b) => b.lastActiveAt.compareTo(a.lastActiveAt));",
                "        ..sort((a, b) => a.lastActiveAt.compareTo(b.lastActiveAt));",
                "close", None),
            "close_tab_drops_children": (
                "closing a tab cuts its children loose",
                "          activeTabId: activeTabId, closeIds: {closeId}, reparent: true);",
                "          activeTabId: activeTabId, closeIds: {closeId}, reparent: false);",
                "closeTab", None),
            "close_subtree_keeps_below": (
                "closing a subtree leaves the tabs below it open",
                "        closeIds: {closeId, ...descendants(tabs, id: closeId).map((t) => t.id)},",
                "        closeIds: {closeId},",
                "closeSubtree", None),
            "close_where_inverted": (
                "the tabs kept are the ones named to close",
                "        closeIds: {for (final t in tabs) if (shouldClose(t)) t.id},",
                "        closeIds: {for (final t in tabs) if (!shouldClose(t)) t.id},",
                "closeWhere", None),
            "normalize_keeps_duplicates": (
                "a tab listed twice is kept twice",
                "      if (!seen.add(t.id)) continue;",
                "      seen.add(t.id);",
                "normalize", None),
            "normalize_keeps_unlisted_parent": (
                "a tab keeps a parent no listed tab is",
                "      if (parent == t.id || !byId.containsKey(parent)) {",
                "      if (parent == t.id) {",
                "normalize", None),
            "rows_around_drops_first": (
                "the first row is hidden though the filter takes it (TAB-031)",
                "        shown[i] = true;",
                "        shown[i] = i > 0;",
                "rowsAround", None),
            "closed_from_adopts_others": (
                "a closed tab takes back the children moved up from the others",
                "                if (from == row.tab.id) child,",
                "                if (from != row.tab.id) child,",
                "closedFrom", None),
            "reopen_adopts_every_sibling": (
                "a reopened tab takes every tab under its parent, not the ones it lost",
                "      if (closed.adopt.contains(t.id) && t.parentId == movedTo) {",
                "      if (closed.adopt.contains(t.id) || t.parentId == movedTo) {",
                "reopen", None),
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


def modules(text):
    """Each module of a translation by name, with its text."""
    starts = [(m.start(), m.group(1)) for m in MODULE.finditer(text)]
    return {name: text[start:(starts[i + 1][0] if i + 1 < len(starts) else len(text))]
            for i, (start, name) in enumerate(starts)}


USES = re.compile(r"^\s*use\s+(?:import\s+|export\s+)?(\w+)", re.M)
CACHE = None
SALT = b""


def module_keys(text):
    """Each module's key: what its proof rests on, the module's own text, the
    texts of the modules it uses in this translation, and SALT."""
    mods = modules(text)
    uses = {n: set(USES.findall(body)) & set(mods) for n, body in mods.items()}
    keys = {}
    for n in mods:
        reach, todo = {n}, [n]
        while todo:
            for d in uses[todo.pop()] - reach:
                reach.add(d)
                todo.append(d)
        h = hashlib.sha256(SALT)
        for m in sorted(reach):
            h.update(b"\0" + m.encode() + b"\0" + mods[m].encode())
        keys[n] = h.hexdigest()
    return keys


def remembered(key):
    try:
        with open(os.path.join(CACHE, key + ".json")) as f:
            return json.load(f)
    except FileNotFoundError:
        return None


def remember(key, value):
    path = os.path.join(CACHE, key + ".json")
    with open(path + ".part", "w") as f:
        json.dump(value, f)
    os.replace(path + ".part", path)


def changed(baseline, text):
    """The modules of [text] to prove when [baseline], the original's
    translation, is proved: every one when a module the methods use differs,
    else the methods' modules that differ, a module's proof resting only on
    its own text and the shared modules'."""
    old, new = modules(baseline), modules(text)
    shared = [m for m in new if not m.startswith("Method_")]
    if set(old) != set(new) or any(old[m] != new[m] for m in shared):
        return None
    return [m for m in new if old[m] != new[m]]


def prove(dart, config, app, source, cls, spec, work, baseline=None):
    """Compiles source, translates cls, proves it: (rejection, {method: failed
    goals}, valid goals, translation), rejection the frame check's message or
    None, the goals counted without the writes clauses when the frame check
    rejects. Given the original's [baseline] translation, only the modules
    that differ from it are proved."""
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
    keys = module_keys(r.stdout)
    if baseline is None:
        done = {m: remembered(k) for m, k in keys.items()}
        only = [m for m in keys if done[m] is None]
        held = sum(d["valid"] for d in done.values() if d is not None)
        if not only:
            return None, {}, held, r.stdout
        rejection, failed, valid = proved(mlw, r.stdout, only)
        if not rejection:
            for m, n in valid.items():
                if not any(home == m for home in failed.get("@modules", ())):
                    remember(keys[m], {"valid": n})
        failed.pop("@modules", None)
        return rejection, failed, held + sum(valid.values()), r.stdout
    only = changed(baseline, r.stdout)
    if only == []:
        return None, {}, 0, r.stdout
    key = hashlib.sha256(SALT + "\0".join(
        keys[m] for m in sorted(only or keys)).encode()).hexdigest()
    done = remembered(key)
    if done is not None:
        return done["rejection"], done["failed"], done["valid"], r.stdout
    rejection, failed, valid = proved(mlw, r.stdout, only)
    failed.pop("@modules", None)
    remember(key, {"rejection": rejection, "failed": failed,
                   "valid": sum(valid.values())})
    return rejection, failed, sum(valid.values()), r.stdout


def proved(mlw, text, only):
    """Proves [only] (every module when None) of the translation [text] at
    [mlw]: (rejection, {method: failed goals, "@modules": modules with a
    failed goal}, {module: valid goals}), the goals counted without the
    writes clauses when the frame check rejects."""
    out = why3(mlw, only, rejects=True)
    rejection = None
    if "Prover result" not in out:
        rejection = (out.strip().splitlines() or ["no output"])[-1]
        stripped = re.sub(r"^\s*writes\s*\{[^}]*\}\s*$", "", text, flags=re.M)
        mlw = os.path.join(os.path.dirname(mlw), "engine_nowrites.mlw")
        with open(mlw, "w") as f:
            f.write(stripped)
        out = why3(mlw, only)
        if "Prover result" not in out:
            sys.exit("why3: %s does not type-check without its writes "
                     "clauses:\n%s" % (mlw, out))
        text = stripped
    home = homes(text)
    failed, valid = {}, {m: 0 for m in (only or modules(text))}
    for method, result in GOAL.findall(out):
        if result == "Valid":
            valid[home[method]] = valid.get(home[method], 0) + 1
        else:
            failed.setdefault(method, []).append(result)
            failed.setdefault("@modules", []).append(home[method])
    return rejection, failed, valid


# Z3 4.8 leaves a ground goal over maps, options and bit-vectors unsolved
# once any quantified axiom sits beside it; with relevancy off it closes them.
# Relevancy off also lets a goal that needs a quantifier's witness exhaust
# memory, which Z3 as configured proves: a goal either proves is proved.
Z3_OPTIONS = "smt.relevancy=0"
# Z3 4.8.12 turns each bv2int it meets into arithmetic over the bits, which
# a goal over a list of indices (a path of row numbers that grows by one)
# exhausts its steps on; without that translation it closes them at once.
Z3_BV_OPTIONS = Z3_OPTIONS + " smt.bv.enable_int2bv=false"
# A goal is limited by Z3's steps, which do not depend on how busy the
# machine is, so a run proves what another run proves; the time limit only
# stops a prover that ignores its steps.
STEPS = "100000000"
# The provers that take only the goals left open count more steps: Z3 as
# configured closes some in under a second past STEPS, which relevancy off
# spent its memory on.
WIDE_STEPS = "1000000000"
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
    version = re.search(r'^version = "(.*)"$', block, re.M).group(1)

    def alternative(name, options):
        b = re.sub(r'^(command(?:_steps)? = ".*?) (%f|-st)', r"\1 %s \2" % options,
                   block, flags=re.M)
        return re.sub(r'^shortcut = "z3"$', 'alternative = "%s"' % name, b, flags=re.M)
    path = os.path.join(out, "why3.conf")
    with open(path, "w") as f:
        f.write("[main]\nrunning_provers_max = %d\n\n[prover]" % os.cpu_count()
                + alternative("webspace", Z3_OPTIONS).rstrip() + "\n\n[prover]"
                + alternative("webspace-bv", Z3_BV_OPTIONS).rstrip() + "\n")
    cvc5 = re.search(r'^name = "CVC5"\n(?:[^\[\n]*\n)*?version = "([^"]*)"$', shown, re.M)
    if not cvc5:
        sys.exit("why3: no CVC5 prover configured; install cvc5, run `why3 config detect`")
    return path, ["Z3,%s,webspace" % version, "Z3,%s,webspace-bv" % version,
                  "Z3,%s" % version, "CVC5,%s" % cvc5.group(1)]


RESULT = re.compile(GOAL.pattern + r"[^\n]*")
MODULE = re.compile(r"^module (\w+)", re.M)
DECL = re.compile(r"^\s*(?:let|lemma|goal|with)\s+(?:(?:rec|ghost|lemma|function)\s+)*(\w+)", re.M)
# The first prover gives up at LIMITS[0]; a module with a goal it left open
# is run again under the next prover's, so a goal either proves is proved.
# CVC5 last: Z3 4.8.12 times out on a congruence over a record's BV64 field
# read as an int (`B.t'int (d a) + 1 = B.t'int (d b)` with `a2 = a`), which
# CVC5 proves at once.
LIMITS = [["-s", STEPS, "-t", "120", "-m", "1000"],
          ["-s", STEPS, "-t", "120", "-m", "1000"],
          ["-s", WIDE_STEPS, "-t", "120", "-m", "4000"],
          ["-s", WIDE_STEPS, "-t", "120", "-m", "4000"]]


def homes(text):
    """The module each declaration of [text] is in, by the declaration's name."""
    starts = [(m.start(), m.group(1)) for m in MODULE.finditer(text)]
    home = {}
    for d in DECL.finditer(text):
        home[d.group(1)] = [name for start, name in starts if start <= d.start()][-1]
    return home


class EncodingFailure(Exception):
    """A goal Why3 could not hand to any prover: its output names no goal
    for it, so a run that went on would count it as never there."""


# Why3 1.6's polymorphic encoding fails on some goals beside a tuple that
# holds a map (a set's add, `Ident (->) is not yet declared`), with no goal
# named in the output; with algebraic types eliminated first they encode.
ENCODING_FAILED = "Failure in transformation"
WITHOUT_ALGEBRAIC = ["-a", "eliminate_algebraic"]


# The address space of one why3 and what it starts: a split that outgrows it
# stops that why3 alone, not the run's other provers.
WHY3_MEMORY = 3 * 1024 ** 3


def why3(mlw, only=None, rejects=False):
    """Why3's output for the first prover, each goal it leaves open given
    as proved where a later prover proves it; [only] the modules to prove,
    every one when None; with [rejects], Why3's own rejection of the file
    (a write it does not see happen), which the caller answers. Raises
    EncodingFailure when a goal reaches no prover."""
    with open(mlw) as f:
        home = homes(f.read())

    def prove(prover, limits, modules=(), transforms=()):
        cmd = ["why3", "--extra-config", EXTRA, "prove", "-L", HERE, "-P", prover]
        cmd += limits + ["-a", "split_vc", *transforms, mlw]
        for m in modules:
            cmd += ["-T", m]

        def bounded():
            resource.setrlimit(resource.RLIMIT_AS, (WHY3_MEMORY, WHY3_MEMORY))
        r = run(cmd, preexec_fn=bounded)
        # 2 is a goal left unproved, 1 with ENCODING_FAILED a goal its
        # encoding could not reach, which the caller answers; a why3 that
        # stopped any other way has reported only some of its goals.
        encoding = r.returncode == 1 and ENCODING_FAILED in r.stderr
        lines = [l for l in r.stderr.splitlines() if not l.startswith("Warning, ")]
        rejected = (rejects and r.returncode == 1 and "Prover result" not in r.stdout
                    and lines and re.match(r'File "[^"]*", line \d+', lines[0]))
        if rejected:
            return r.stdout + r.stderr
        if not (r.returncode in (0, 2) or encoding) or "Fatal error" in r.stderr:
            sys.exit("why3 stopped (%d) on %s: %s" % (
                r.returncode, mlw, (r.stderr.strip().splitlines() or [""])[-1][:200]))
        return r.stdout + r.stderr

    transforms = []
    out = prove(PROVER[0], LIMITS[0], only or ())
    if ENCODING_FAILED in out:
        transforms = WITHOUT_ALGEBRAIC
        out = prove(PROVER[0], LIMITS[0], only or (), transforms)
        if ENCODING_FAILED in out:
            raise EncodingFailure("%s: %s" % (mlw, out[out.index(ENCODING_FAILED):][:300]))
    for prover, limits in zip(PROVER[1:], LIMITS[1:]):
        found = RESULT.findall(out)
        nth, place = {}, []
        for goal, _ in found:
            place.append(nth.get(goal, 0))
            nth[goal] = place[-1] + 1
        open_ = [i for i, (_, r) in enumerate(found) if r != "Valid"]
        if not open_:
            break
        tasks = goal_tasks(prover, mlw, sorted({home[found[i][0]] for i in open_}),
                           transforms)
        files = []
        for i in open_:
            goal, k = found[i][0], place[i]
            files.append(next((p for vc in ("qtvc", "") for p in glob.glob(
                glob.escape("%s%s%s" % (tasks.prefix(home[goal], goal), vc, k or ""))
                + ".*")), None))
            if files[-1] is None:
                sys.exit("why3: no task for goal %s #%d of %s under %s"
                         % (goal, k, mlw, prover))
        with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
            proved = dict(zip(open_, pool.map(
                lambda f: tasks.proves(f, limits), files)))
        count = iter(range(len(found)))

        def merged(m):
            i = next(count)
            if proved.get(i):
                head = m.group(0)[:m.group(0).index("Prover result is: ")]
                return head + "Prover result is: Valid (%s)" % prover
            return m.group(0)
        out = RESULT.sub(merged, out)
    return out


class goal_tasks:
    """[modules] of [mlw] split into one task file per goal for [prover], in
    its driver's format, so a later prover runs only the goals the earlier
    ones left open: a goal's k-th split is <prefix>qtvc<k>, the first with
    no number, as Why3 names them."""

    def __init__(self, prover, mlw, modules, transforms=()):
        name, version, *alt = prover.split(",")
        shown = run(["why3", "--extra-config", EXTRA, "config", "show"]).stdout
        for block in shown.split("[prover]")[1:]:
            block = block.split("\n[")[0]
            field = {k: v for k, v in re.findall(r'^(\w+) = "(.*)"$', block, re.M)}
            if (field.get("name"), field.get("version"), field.get("alternative", "")) == (
                    name, version, alt[0] if alt else ""):
                break
        else:
            sys.exit("why3: no prover %s configured" % prover)
        self.command = field["command_steps"]
        datadir = run(["why3", "--print-datadir"]).stdout.strip()
        driver = os.path.join(datadir, "drivers", field["driver"] + ".drv")
        self.dir = mlw + ".tasks." + re.sub(r"\W", "_", prover)
        shutil.rmtree(self.dir, ignore_errors=True)
        os.makedirs(self.dir)
        cmd = ["why3", "--extra-config", EXTRA, "prove", "-L", HERE, "-D", driver,
               "-a", "split_vc", *transforms, mlw, "-o", self.dir]
        for m in modules:
            cmd += ["-T", m]
        r = run(cmd)
        if r.returncode:
            sys.exit("why3: no tasks for %s:\n%s" % (mlw, r.stdout + r.stderr))
        self.stem = os.path.splitext(os.path.basename(mlw))[0]

    def prefix(self, module, goal):
        return os.path.join(self.dir, "%s-%s-%s" % (self.stem, module, goal))

    def proves(self, task, limits):
        """Whether the prover shows [task] valid within [limits] (Why3's -s,
        -t and -m)."""
        limit = dict(zip(limits[::2], limits[1::2]))
        cmd = shlex.split(self.command.replace("%S", limit["-s"]).replace("%f", task))
        memory = int(limit["-m"]) * 1024 * 1024

        def bounded():
            resource.setrlimit(resource.RLIMIT_AS, (memory, memory))
        try:
            r = subprocess.run(cmd, capture_output=True, text=True,
                               timeout=float(limit["-t"]), preexec_fn=bounded)
        except subprocess.TimeoutExpired:
            return False
        return r.stdout.split("\n", 1)[0].strip() == "unsat"


# Every library of the app the engines reach is translated, each named by its
# file's name alone, which the translator holds unique.
APP = "package:webspace/"


def library_file(root, name):
    """The one file under lib/ named [name], as a safety module's stem names it."""
    found = glob.glob(os.path.join(root, "lib", "**", name), recursive=True)
    if len(found) != 1:
        sys.exit("why3: %d files under lib/ are named %s" % (len(found), name))
    return found[0]


_DIRECTIVE = re.compile(
    r"^\s*(?:import|export|part)\s+'([^']+)'((?:\s+if\s*\([^)]*\)\s*'[^']+')*)", re.M)
_BRANCH = re.compile(r"if\s*\(\s*([\w.]+)\s*(?:==\s*'?(\w+)'?\s*)?\)\s*'([^']+)'")
# The `dart.library.*` a device build has; a web build has the others.
_DEVICE_LIBRARIES = ("dart.library.io", "dart.library.ffi", "dart.library.isolate")
_NEEDS_FLUTTER = ("package:flutter/", "package:flutter_", "dart:ui")
# What only a web build has, which the branch a device build takes of a
# conditional import never reaches: a library that does is the web's.
_NEEDS_WEB = ("dart:ui_web", "dart:js_interop", "dart:js_interop_unsafe", "dart:js_util",
              "dart:html", "dart:js", "package:web/")
# The design tools' entrypoints, which only a web build runs (DESIGN-001).
_WEB_ENTRYPOINTS = ("design_app" + os.sep, "design_gallery" + os.sep)


def plain_dart(lib):
    """Each library under [lib] that no import, export or part, followed
    through the app's own files on every branch of a conditional one, takes
    to Flutter: those plain Dart may compile. A part is no library of its
    own."""
    return _libraries(lib, _NEEDS_FLUTTER, every_branch=True)


def device_dart(lib):
    """Each library under [lib] a device build compiles: every one but the
    web's, following the branch of each conditional import a device takes
    (the first whose `dart.library.io` or the like holds, else the default,
    which the app writes web first)."""
    return [n for n in _libraries(lib, _NEEDS_WEB, every_branch=False)
            if not n.startswith(_WEB_ENTRYPOINTS)]


def _libraries(lib, needs, every_branch):
    files = sorted(os.path.relpath(p, lib) for p in
                   glob.glob(os.path.join(lib, "**", "*.dart"), recursive=True)
                   if os.sep + "gen" + os.sep not in p)
    deps, parts = {}, set()
    for name in files:
        with open(os.path.join(lib, name), encoding="utf-8") as f:
            text = f.read()
        if re.search(r"^\s*part\s+of\b", text, re.M):
            parts.add(name)
        out = []
        for m in _DIRECTIVE.finditer(text):
            branches = _BRANCH.findall(m.group(2))
            device = [u for cond, value, u in branches
                      if cond in _DEVICE_LIBRARIES and value in ("", "true")]
            for u in ([m.group(1)] + [u for _c, _v, u in branches] if every_branch
                      else device[:1] or [m.group(1)]):
                if u.startswith("package:webspace/"):
                    out.append(os.path.normpath(u[len("package:webspace/"):]))
                elif ":" in u:
                    out.append(u)
                else:
                    out.append(os.path.normpath(os.path.join(os.path.dirname(name), u)))
        deps[name] = out
    found = {}

    def reaches(name, seen):
        if name in found:
            return found[name]
        if name.startswith(needs):
            return True
        if name not in deps or name in seen:
            return False
        seen.add(name)
        r = any(reaches(d, seen) for d in deps[name])
        if r:
            found[name] = True
        return r

    return [n for n in files if n not in parts and not reaches(n, set())]


def flutter_compiler(dart, work):
    """The command that compiles a library with Flutter's to Kernel, as
    `flutter test` does: the front end server of the Flutter SDK whose Dart
    [dart] runs, on its patched SDK. None where that Dart is no Flutter's."""
    os.makedirs(work, exist_ok=True)
    probe = os.path.join(work, "where.dart")
    with open(probe, "w") as f:
        f.write("import 'dart:io';\n\nvoid main() => print(Platform.resolvedExecutable);\n")
    r = run(dart + [probe])
    if r.returncode:
        return None
    sdk = os.path.dirname(os.path.dirname(os.path.realpath(r.stdout.strip().splitlines()[-1])))
    flutter = os.path.dirname(os.path.dirname(os.path.dirname(sdk)))
    runtime = os.path.join(sdk, "bin", "dartaotruntime")
    server = os.path.join(sdk, "bin", "snapshots", "frontend_server_aot.dart.snapshot")
    patched = os.path.join(flutter, "bin", "cache", "artifacts", "engine", "common",
                           "flutter_patched_sdk")
    if not all(os.path.exists(p) for p in (runtime, server, os.path.join(patched, "platform_strong.dill"))):
        return None
    return [runtime, server, "--sdk-root", patched + os.sep, "--target=flutter"]


def compile_kernel(dart, flutter, app, main_dart, dill):
    """[main_dart] compiled to [dill]: with Flutter's front end where there
    is one, else plain Dart's. The error text, or None."""
    if flutter is None:
        r = run(dart + ["compile", "kernel", "--packages=" + app, "-o", dill, main_dart])
        return (r.stdout + r.stderr) if r.returncode else None
    r = run(flutter + ["--packages=" + app, "--output-dill", dill, main_dart])
    # The server answers with a line naming the dill and its error count.
    last = (r.stdout.strip().splitlines() or [""])[-1].split()
    if r.returncode or len(last) < 3 or last[-1] != "0":
        return "\n".join(l for l in (r.stdout + r.stderr).splitlines()
                         if not l.startswith(("+file:", "-file:")))
    return None


def coverage(dart, config, app, root, work):
    """Methods of the app the translator takes, as `kernel2why.dart
    coverage` counts them: with a Flutter SDK, every library a device build
    compiles; else every library under lib/ that plain Dart compiles. With
    the Kernel the proofs take: the app's, else plain Dart's."""
    flutter = flutter_compiler(dart, work)
    if flutter is None:
        return _counted(dart, config, work,
                        *_plain_kernel(dart, app, root, os.path.join(work, "plain")))
    engines = ["package:webspace/" + n for n in device_dart(os.path.join(root, "lib"))]
    main_dart = os.path.join(work, "main.dart")
    with open(main_dart, "w") as f:
        f.write("".join("// ignore: unused_import\nimport '%s';\n" % u for u in engines)
                + "\nvoid main() {}\n")
    dill = os.path.join(work, "main.dill")
    failed = compile_kernel(dart, flutter, app, main_dart, dill)
    if failed:
        sys.exit("why3: the app's libraries do not compile together:\n%s" % failed[-4000:])
    return _counted(dart, config, work, engines, dill)


def _plain_kernel(dart, app, root, work):
    """(the libraries under lib/ plain Dart compiles, their Kernel)."""
    os.makedirs(work, exist_ok=True)

    def compiles(name):
        one = os.path.join(work, name[:-len(".dart")].replace("/", "__"))
        os.makedirs(one, exist_ok=True)
        main_dart = os.path.join(one, "main.dart")
        with open(main_dart, "w") as f:
            f.write("// ignore: unused_import\nimport 'package:webspace/%s';"
                    "\n\nvoid main() {}\n" % name)
        return not run(dart + ["compile", "kernel", "--packages=" + app, "-o",
                               os.path.join(one, "main.dill"), main_dart]).returncode

    lib = os.path.join(root, "lib")
    names = plain_dart(lib)
    with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
        engines = ["package:webspace/" + n
                   for n, ok in zip(names, pool.map(compiles, names)) if ok]
    main_dart = os.path.join(work, "main.dart")
    with open(main_dart, "w") as f:
        f.write("".join("// ignore: unused_import\nimport '%s';\n" % u for u in engines)
                + "\nvoid main() {}\n")
    dill = os.path.join(work, "main.dill")
    r = run(dart + ["compile", "kernel", "--packages=" + app, "-o", dill, main_dart])
    if r.returncode:
        sys.exit("why3: the plain Dart libraries do not compile together:\n%s" % (r.stdout + r.stderr))
    return engines, dill


def _counted(dart, config, work, engines, dill):
    r = run(dart + ["--packages=" + config, os.path.join(HERE, "kernel2why.dart"),
                    "coverage", dill, APP])
    if r.returncode:
        sys.exit("why3: coverage failed:\n%s" % (r.stdout + r.stderr))
    with open(os.path.join(work, "coverage.txt"), "w") as f:
        f.write(r.stdout)
    m = re.search(r"methods translated: (\d+) / (\d+)", r.stdout)
    return len(engines), int(m.group(1)), int(m.group(2)), dill


SAFETY_GOAL = re.compile(
    r'File "[^"]*", line (\d+), characters[^\n]*\n(?:Sub-goal .*? of goal|Goal) '
    r"(\w+?)(?:'vc)?\.\nProver result is: (\w+)")


# Loop invariants a model proposed for methods the no-contract proof left
# open, one <stem>.mlw per class: kept only while the prover accepts each
# with its loop, and only where it closes the method it names. And what a
# method returns (`ensures <method>`), which its own body must prove and
# every caller takes: kept only while the method proves safe with it and
# each caller it names (`ensures <method> closes <stem>/<caller> ...`) proves safe
# with it and open without it.
PROPOSALS = os.path.join(HERE, "invariants")


# A class's bounds (`fieldBounds`) are Why3 type invariants of its record:
# its witness, each method's keeping them and each call's meeting them.
BOUND_GOAL = re.compile(
    r'File "[^"]*", line \d+, characters[^\n]*\n(?:Sub-goal Type invariant of goal \w+|Goal (\w+?))'
    r"(?:'vc)?\.\nProver result is: (\w+)")
DEFS = re.compile(r"^module (\w+)Defs$(.*?)^end$", re.M | re.S)


def bounds_broken(text, out):
    """Whether a run [out] of the translation [text] left a goal of its
    class's bounds open: the record's witness, or a type invariant."""
    defs = DEFS.search(text)
    record = defs.group(1)[:1].lower() + defs.group(1)[1:]
    return any(result != "Valid" for goal, result in BOUND_GOAL.findall(out)
               if goal in ("", record))


def safety(dart, config, dill, prefix, work, proposals=PROPOSALS):
    """Every method of the libraries under [prefix] the translator takes,
    proved with no contract: only Dart's own obligations (no null unwrapped,
    no index out of range, no division by zero, every assert), each method in
    a file with what it calls, its leading asserts and its class's
    constructor asserts its preconditions, and the loop invariants
    [proposals] holds. {class/method: outcome}, an outcome {"untyped": why}
    or {"goals": [[line, function, result]]}."""
    dropped = set()
    while True:
        outcomes = _safety_once(dart, config, dill, prefix, work, proposals, dropped)
        broken = {k.split("/")[0] for k, o in outcomes.items() if o.get("bounds") == "broken"}
        if not broken - dropped:
            return outcomes
        dropped |= broken


def _safety_once(dart, config, dill, prefix, work, proposals, dropped):
    """[safety] with the bounds of the classes in [dropped] left out."""
    for old in (work, work + ".plain", work + ".forward", work + ".candidates",
                work + ".forward.candidates", work + ".plain.forward"):
        if os.path.isdir(old):
            shutil.rmtree(old)
    os.makedirs(work)
    unbounded = work + ".unbounded"
    with open(unbounded, "w") as f:
        f.write("".join(c + "\n" for c in sorted(dropped)))
    r = run(dart + ["--packages=" + config, os.path.join(HERE, "kernel2why.dart"),
                    "safety", dill, prefix, work, proposals, unbounded])
    if r.returncode:
        sys.exit("why3: safety translation failed:\n%s" % (r.stdout + r.stderr))
    files = sorted(os.path.join(d, f) for d, _, fs in os.walk(work) if d != work
                   for f in fs if f.endswith(".mlw"))

    def one(path):
        """A module's outcome: first as it reads with no loop bound the
        translation proposed, which is what earlier runs proved and so what
        the cache holds; only where that does not prove, with them."""
        with open(path) as f:
            text = f.read()
        plain = "".join(line for line in text.splitlines(keepends=True)
                        if "[@candidate]" not in line)
        if plain == text:
            return proved(path, text, root=work)
        moved = os.path.join(work + ".plain", os.path.relpath(path, work))
        os.makedirs(os.path.dirname(moved), exist_ok=True)
        with open(moved, "w") as f:
            f.write(plain)
        first = proved(moved, plain, root=work + ".plain")
        if "goals" in first and first.get("bounds") != "broken" \
                and all(r == "Valid" for _l, _g, r in first["goals"]):
            return first
        return proved(path, text, root=work)

    def proved(path, text, *, root):
        key = "safety-v3-" + module_keys(text)["Safety"]
        known = remembered(key)
        if known is not None and not outgrown(known):
            return known
        t = run(["why3", "prove", "--type-only", "-L", HERE, path])
        errors = [l for l in (t.stdout + t.stderr).splitlines()
                  if l.strip() and not l.startswith("Warning")]
        defs = DEFS.search(text)
        bounded = defs is not None and "  invariant {" in defs.group(2)

        def attempt(file, body):
            try:
                out = why3(file, [defs.group(1) + "Defs", "Safety"] if bounded else ["Safety"])
                tried = {"goals": [[int(line), goal, result] for line, goal, result
                                   in SAFETY_GOAL.findall(out)]}
                if bounded:
                    tried["bounds"] = "broken" if bounds_broken(body, out) else "held"
                return tried
            except SystemExit as e:
                tried = {"untyped": "a prover's task: %s" % str(e).splitlines()[-1][:160]}
                if "out of memory" in str(e).lower():
                    tried["outgrown"] = True
                return tried
            except EncodingFailure:
                return {"goals": [[0, "a goal no prover was given", "Failure"]]}

        if errors:
            outcome = {"untyped": errors[-1][:200]}
        else:
            outcome = settled(path, text, attempt(path, text), attempt, work=root)
            if outgrown(outcome) and not bounded:
                outcome = forward(path, text, work=root) or dict(outcome, forward=False)
        remember(key, outcome)
        return outcome

    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        outcomes = list(pool.map(one, files))
    return {os.path.relpath(p, work)[:-len(".mlw")]: o for p, o in zip(files, outcomes)}


def outgrown(outcome):
    """Whether why3 ran out of memory on the module of [outcome] before it was
    tried forward."""
    said = outcome.get("untyped", "").lower()
    return ("outgrown" in outcome or "stopped (-6)" in said
            or "out of memory" in said or "anomaly: out of" in said) \
        and "forward" not in outcome


def forward(path, text, *, work):
    """The outcome of [path]'s module with each function's goals made forward,
    by strongest postcondition (Why3's `vc:sp`), or None where it outgrows the
    memory again. A lowered switch or pattern leaves its block by a raise at
    each case, and the default weakest precondition copies what follows once
    per exit, so blocks in a row multiply; forward, it grows with the code.
    Sound either way, so a module tries it only once the default outgrew."""
    moved = os.path.join(work + ".forward", os.path.relpath(path, work))
    os.makedirs(os.path.dirname(moved), exist_ok=True)
    text = re.sub(r"^= ", "= [@vc:sp] ", text, flags=re.M)
    with open(moved, "w") as f:
        f.write(text)

    def attempt(file, _body):
        try:
            out = why3(file, ["Safety"])
        except SystemExit:
            return None
        except EncodingFailure:
            return {"goals": [[0, "a goal no prover was given", "Failure"]]}
        return {"goals": [[int(line), goal, result] for line, goal, result
                          in SAFETY_GOAL.findall(out)], "forward": True}

    first = attempt(moved, text)
    return first and settled(moved, text, first, attempt, work=work + ".forward")


def settled(path, text, outcome, attempt, *, work):
    """[outcome] with the loop bounds the translation proposed (`[@candidate]`)
    whose own goals fail dropped, and the module proved again, until every
    one left proves where the loop starts and at each step (Houdini), for at
    most two rounds: a bound still failing after them leaves the method open,
    which costs completeness, never soundness. A line dropped is left blank,
    so the goals keep their lines."""
    lines = text.split("\n")
    moved = os.path.join(work + ".candidates", os.path.relpath(path, work))
    for _ in range(2):
        if not outcome or "goals" not in outcome:
            return outcome
        broken = {line for line, _goal, result in outcome["goals"]
                  if result != "Valid" and 0 < line <= len(lines)
                  and "[@candidate]" in lines[line - 1]}
        if not broken:
            return outcome
        for line in broken:
            lines[line - 1] = ""
        os.makedirs(os.path.dirname(moved), exist_ok=True)
        with open(moved, "w") as f:
            f.write("\n".join(lines))
        outcome = attempt(moved, "\n".join(lines))
    return outcome


def starved_why3_refused():
    """Planted: a why3 starved of memory, which reports none of its goals,
    must not read as a proof."""
    global WHY3_MEMORY
    kept, WHY3_MEMORY = WHY3_MEMORY, 40 * 1024 * 1024
    try:
        why3(os.path.join(HERE, "dart.mlw"))
    except SystemExit as e:
        print("  OK   starved_why3 caught: %s" % str(e).splitlines()[0][:120])
        return 1
    finally:
        WHY3_MEMORY = kept
    sys.exit("FAIL starved_why3: a why3 out of memory read as a proof")


def obligations(outcome):
    """The goals of [outcome] the code owes, not its vacuity checks."""
    return [g for g in outcome["goals"] if not g[1].startswith("vacuity_")]


def verdict(outcome):
    """SAFE, OPEN, VACUOUS or UNTYPED, and what it says. VACUOUS: a method's
    assumptions (its leading asserts, its class's constructor asserts)
    contradict each other, so false follows and every goal proves."""
    if "untyped" in outcome:
        return "UNTYPED", outcome["untyped"]
    vacuous = ["%s line %d" % (g[len("vacuity_"):], l) for l, g, r in outcome["goals"]
               if g.startswith("vacuity_") and r == "Valid"]
    if vacuous:
        return "VACUOUS", ", ".join(vacuous)
    owed = obligations(outcome)
    open_ = ["%s line %d" % (g, l) for l, g, r in owed if r != "Valid"]
    if open_:
        return "OPEN", ", ".join(open_)
    return "SAFE", "%d goals" % len(owed)


def safety_report(outcomes, path):
    """Writes each method's verdict to [path]: (methods, safe, obligations)."""
    lines, safe, owed = [], 0, 0
    for name, o in sorted(outcomes.items()):
        kind, said = verdict(o)
        lines.append("%-8s %s: %s" % (kind, name, said))
        if kind == "SAFE":
            safe += 1
            owed += len(obligations(o))
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")
    return len(outcomes), safe, owed


# Mistakes planted in the code the no-contract proof must catch: each
# method proved safe as written, and open with the mistake, which compiles,
# or vacuous where the mistake is an assumption that contradicts another,
# or refused where the translation could not show it (two names of one
# collection while it changes in place).
# (why, file under lib/ named once, class or "_", method, old, new[, kind])
SAFETY_MISTAKES = {
    "inferred_bound_one_past": (
        "an ID3 header's size byte read one past the ten its loop's inferred bounds allow",
        "media_metadata_strip.dart", "_", "stripId3Tags",
        "        (raw[start + 9] & 0x7f);",
        "        (raw[start + 10] & 0x7f);"),
    "forward_reads_past_a_list": (
        "an archive's version read one past a list of one, in a method only proved forward",
        "archive.dart", "ArchiveState", "fromJson",
        "      final int version => version,",
        "      final int version => [version][1],"),
    "pattern_read_past_its_match": (
        "a listing's slug read one segment past what its pattern matched",
        "web_extension_source.dart", "_", "amoListing",
        "[final app, 'addon', final slug, ...] when _isAmoApp(app) => slug,",
        "[final app, 'addon', final slug, ...] when _isAmoApp(app) => segments[3],"),
    "length_less_more_than_it_holds": (
        "a word read three from the end of a line of two words",
        "tor_control_link.dart", "_", "torExitAddresses",
        "words.length >= 8 ? words[words.length - 3]",
        "words.length >= 2 ? words[words.length - 3]"),
    "u32_written_past_its_bytes": (
        "a four-byte integer written through a view of three bytes",
        "web_extension_backup_engine.dart", "_", "u32",
        "Uint8List(4)..buffer.asByteData().setUint32(0, n)",
        "Uint8List(3)..buffer.asByteData().setUint32(0, n)"),
    "bytes_unequal_lengths": (
        "a byte comparison reads past the shorter list",
        "passkey_engine.dart", "PasskeyEngine", "equalBytes",
        "    if (a.length != b.length) return false;\n    var diff = 0;",
        "    var diff = 0;"),
    "closed_tabs_may_be_empty": (
        "a close's first tab, once nothing says a close holds one",
        "recently_closed.dart", "ClosedTabs", "get_first",
        "\n      : assert(tabs.isNotEmpty, 'a close takes at least the tab asked for');",
        ";"),
    "www_prefix_too_short": (
        "the cut after www. made on a shorter prefix",
        "url_host.dart", "_", "host_get_withoutWww",
        "startsWith('www.') ? Host._(substring(4))",
        "startsWith('ww') ? Host._(substring(4))"),
    "icon_edge_unwrapped_null": (
        "a stored icon size unwrapped where it may be absent",
        "site_icon_engine.dart", "_", "shouldReplaceSiteIcon",
        "  if (storedEdge == null) return true;\n  if (newEdge > storedEdge) return true;",
        "  if (storedEdge == null && newEdge < 0) return true;\n"
        "  if (newEdge > storedEdge!) return true;"),
    "level_asserts_contradict": (
        "a level asserted both at least 1 and below it, which proves anything",
        "dns_level_mask_engine.dart", "_", "dnsLevelBit",
        "  assert(level >= 1, 'a blocklist level is 1 or more');\n",
        "  assert(level >= 1, 'a blocklist level is 1 or more');\n"
        "  assert(level < 1, 'a level below 1');\n",
        "VACUOUS"),
    "bom_read_past_short_list": (
        "a byte order mark read from a list too short to hold one",
        "web_extension_package_engine.dart", "_", "withoutBom",
        "    bytes.length >= 3 &&\n        bytes[0] == 0xef &&",
        "    bytes.length >= 2 &&\n        bytes[0] == 0xef &&"),
    "suppression_expiry_unwrapped": (
        "a suppression's expiry unwrapped where the map may hold none",
        "external_url_engine.dart", "ExternalUrlSuppressor", "checkExpiry",
        "    if (expiry == null) return false;\n    if (DateTime.now().isAfter(expiry)) {",
        "    if (DateTime.now().isAfter(expiry!)) {"),
    "daily_bucket_unwrapped": (
        "a day's bucket unwrapped in a generated list where the day may have none",
        "block_stats_engine.dart", "BlockStatsEngine", "dailyTotals",
        "      final bucket = _days[key];\n      if (bucket == null) return 0;\n",
        "      final bucket = _days[key]!;\n"),
    "intent_fallback_read_when_absent": (
        "an intent's fallback read once nothing says it was given",
        "external_url_engine.dart", "ExternalUrlParser", "intentToWebUrl",
        "    if (fallback != null && fallback.isNotEmpty) {\n      final parsed = Uri.tryParse(fallback);",
        "    if (fallback?.isNotEmpty ?? true) {\n      final parsed = Uri.tryParse(fallback!);"),
    "level_guard_lets_zero": (
        "a level started without the guard that keeps it at 1 or more",
        "dns_level_mask_engine.dart", "DnsLevelSetsBuilder", "startLevel",
        "    if (level < 1 || level > kDnsMaxLevel) {",
        "    if (level < 0 || level > kDnsMaxLevel) {"),
    "pattern_search_from_past_the_end": (
        "a search for a pattern from one past where the parser stands, "
        "which may be past the end of the text",
        "icu_message.dart", "_Parser", "nextBrace",
        "source.indexOf(_brace, _at);",
        "source.indexOf(_brace, _at + 1);"),
    "loop_element_emptied_read_through_list": (
        "a list's element emptied by the loop's name and read through the "
        "list, which a copy per name proves safe",
        "passkey_engine.dart", "PasskeyEngine", "equalBytes",
        "    if (a.length != b.length) return false;\n    var diff = 0;",
        "    if (a.length != b.length) return false;\n    final rows = [[...a]];\n"
        "    for (final row in rows) {\n      row.clear();\n    }\n"
        "    var diff = rows.first.first;",
        "REFUSED"),
    "alias_emptied_before_read": (
        "a list emptied through one name and read through another, which a "
        "copy per name proves safe",
        "passkey_engine.dart", "PasskeyEngine", "equalBytes",
        "    if (a.length != b.length) return false;\n    var diff = 0;",
        "    if (a.length != b.length) return false;\n    final kept = [...a];\n"
        "    var view = kept;\n    kept.clear();\n"
        "    var diff = b.isEmpty ? 0 : view.first;",
        "REFUSED"),
    "callback_assumed_to_leave_field": (
        "a field read as it was before a callback given to the method ran, "
        "which a callback read as a function of its arguments alone proves",
        "tab_handling_gate.dart", "TabHandlingGate", "deferUntilIdle",
        "  void deferUntilIdle(void Function() task) => _deferred = task;",
        "  void deferUntilIdle(void Function() task) {\n    if (_deferred == null) {\n"
        "      _deferred = task;\n      return;\n    }\n    task();\n"
        "    _deferred = _deferred!;\n  }",
        "OPEN"),
    "alias_emptied_read_by_first_name": (
        "a list emptied through a second name and read through the first, "
        "which a copy per name proves safe",
        "passkey_engine.dart", "PasskeyEngine", "equalBytes",
        "    if (a.length != b.length) return false;\n    var diff = 0;",
        "    if (a.length != b.length) return false;\n    final kept = [...a];\n"
        "    final view = kept;\n    view.clear();\n"
        "    var diff = b.isEmpty ? 0 : kept.first;",
        "OPEN"),
    "kept_bytes_changed_after_keep": (
        "an icon's bytes kept by the engine, then blanked in place before "
        "the list holding them is read again, which a change to another "
        "type's collection leaves alone",
        "site_icon_engine.dart", "SiteIconEngine", "judgeHeld",
        "    final held = List.of(_held);\n",
        "    final held = List.of(_held);\n"
        "    if (held.isNotEmpty) held.first.fillRange(0, 0, 0);\n",
        "REFUSED"),
    "kept_bytes_changed_through_byte_view": (
        "an icon's bytes kept by the engine, then changed through a ByteData "
        "view of their buffer, a type a Uint8List is not",
        "site_icon_engine.dart", "SiteIconEngine", "judgeHeld",
        "    final held = List.of(_held);\n",
        "    final held = List.of(_held);\n"
        "    if (held.isNotEmpty) held.first.buffer.asByteData().setUint8(0, 0);\n",
        "REFUSED"),
    "query_cut_past_its_end": (
        "the trailing question mark cut one past the end of the URL a "
        "replaced query leaves",
        "clearurl_engine.dart", "ClearUrlRules", "clean_p",
        "url = url.substring(0, url.length - 1);",
        "url = url.substring(0, url.length + 1);"),
    "list_kept_then_grown_by_local_function": (
        "a list handed to a plan, then grown by a local function called "
        "after, which runs where it is called and nowhere else",
        "ubo_backup_import.dart", "_", "planUboImport",
        "  return UboImportPlan(\n    enableIds: enable,\n",
        "  final first = UboImportPlan(\n    enableIds: enable,\n    addLists: add,\n"
        "    unresolvedKeys: unresolved,\n    userFilters: null,\n"
        "    userFiltersEnabled: false,\n    trustedHosts: trusted,\n"
        "    unsupportedTrusted: unsupported,\n    droppedRuleCount: 0,\n  );\n"
        "  for (final key in backup.selectedLists) {\n    want(key, name: key);\n  }\n"
        "  return UboImportPlan(\n    enableIds: first.enableIds,\n",
        "REFUSED"),
    "unread_group_made_optional": (
        "the count's group made optional, so the match may lack the group "
        "the parse reads: a constant pattern's facts are its own",
        "background_wake_engine.dart", "_", "unreadCountFromTitle",
        r"RegExp(r'\((\d{1,5})\+?\)')",
        r"RegExp(r'\((\d{1,5})?\+?\)')"),
    "kept_list_sorted_by_another_name": (
        "a list two configurations hold, sorted in place through a local "
        "name for it, which a copy per holder shows unsorted",
        "tor_bridges.dart", "TorBridgeConfig", "copyWith",
        "    if (!enabled) return true;\n    if (transport.worksWithoutBridgeLine)",
        "    if (!enabled) return true;\n    final shown = lines;\n"
        "    shown.sort((a, b) => a.raw.compareTo(b.raw));\n"
        "    if (transport.worksWithoutBridgeLine)",
        "REFUSED"),
    "state_kept_across_await": (
        "a field assumed unchanged across an await, which other code may set "
        "while it waits",
        "tor_engine.dart", "TorEngine", "hydrateBridges",
        "    final loaded = await loader();\n    if (loaded == null) return;",
        "    final loaded = await loader();\n"
        "    assert(!_bridgesHydrated, 'nothing hydrated while the loader ran');\n"
        "    if (loaded == null) return;"),
    "view_kept_across_await": (
        "another object's state read as fixed across an await, which other "
        "code may change while it waits",
        "tor_engine.dart", "TorEngine", "hydrateBridges",
        "    final loaded = await loader();\n    if (loaded == null) return;",
        "    final held = _pins.isHeld;\n"
        "    final loaded = await loader();\n"
        "    assert(_pins.isHeld == held, 'the exit pins held as before the loader ran');\n"
        "    if (loaded == null) return;"),
    "state_kept_across_callback": (
        "a field assumed unchanged across a call of a function value, whose "
        "code may set it",
        "tor_engine.dart", "TorEngine", "nudgeBridges",
        "    unawaited(nudge(up.host, port: up.port));\n  }",
        "    final pending = nudge(up.host, port: up.port);\n"
        "    assert(_bridgesInForce != null, 'the bridges still in force once the nudge is sent');\n"
        "    unawaited(pending);\n  }"),
    "proxy_type_past_end": (
        "a stored proxy type read one past the last type",
        "proxy.dart", "UserProxySettings", "typeFromIndex",
        "i >= ProxyType.values.length", "i > ProxyType.values.length"),
    "os_major_may_be_absent": (
        "the major version's group made optional, so the match may lack it",
        "apple_os_floor.dart", "_", "appleOsMeetsFloor",
        r"RegExp(r'(\d+)(?:\.(\d+))?')", r"RegExp(r'(\d+)?(?:\.(\d+))?')"),
    "os_minor_group_gone": (
        "the minor version read from a group the pattern no longer opens",
        "apple_os_floor.dart", "_", "appleOsMeetsFloor",
        r"RegExp(r'(\d+)(?:\.(\d+))?')", r"RegExp(r'(\d+)(?:\.\d+)?')"),
    "bracket_alone_unwrapped": (
        "a host that only opens a bracket unwrapped as if it closed one too: "
        "\"[\" has no inside",
        "proxy.dart", "ProxyAddress", "get_socketHost",
        "urlHost.startsWith('[') && urlHost.endsWith(']')",
        "urlHost.startsWith('[')"),
    "unwakeable_forces_reason": (
        "a closure's null check made unconditional, so a candidate with no reason fails it",
        "background_wake_engine.dart", "WakeCalls", "get_unwakeable",
        "(c) => !{null, WakeSkip.legacyIsolation}.contains(c.headlessBlocked),",
        "(c) => !{WakeSkip.legacyIsolation}.contains(c.headlessBlocked!),"),
    "take_steps_over_two": (
        "a take steps over two tokens, past the end of the list its position\n"
        "is bounded by",
        "filter_list_preparser.dart", "_ExprParser", "take",
        "    _at++;\n    return true;",
        "    _at += 2;\n    return true;"),
    "bucket_read_while_empty": (
        "a map's value read before anything is added to it",
        "archive_membership_engine.dart", "ArchiveMembershipEngine", "record",
        "        if (!bucket.contains(sid)) bucket.add(sid);",
        "        if (bucket.first != sid && !bucket.contains(sid)) bucket.add(sid);"),
    "settle_kind_without_its_time": (
        "a constructor whose kind says loaded while it keeps no time, so the\n"
        "loaded case unwraps a time that may be absent",
        "background_wake_engine.dart", "WakeSettle", "describe",
        "  const WakeSettle.neverLoaded()\n      : kind = WakeSettleKind.neverLoaded,",
        "  const WakeSettle.neverLoaded()\n      : kind = WakeSettleKind.loaded,"),
    "settle_time_may_be_absent": (
        "the loaded constructor takes a time that may be absent",
        "background_wake_engine.dart", "WakeSettle", "describe",
        "  const WakeSettle.loaded(Duration this.after)",
        "  const WakeSettle.loaded(Duration? this.after)"),
    "crx3_header_read_unchecked": (
        "a version 3 package's header length is used though it may be missing",
        "web_extension_package_engine.dart", "_", "envelopeOf",
        "        if (header == null) return const NoArchive(Truncated());\n"
        "        return _archiveAt(b, format: PackageFormat.crx3, offset: 12 + header);",
        "        return _archiveAt(b, format: PackageFormat.crx3, offset: 12 + header!);"),
    "optional_group_read_as_present": (
        "a static pattern's group made optional, then read as though every match had it",
        "user_agent_identity.dart", "_", "describeOs",
        r"RegExp(r'\bMac OS X (\d+(?:[._]\d+)*)');",
        r"RegExp(r'\bMac OS X (\d+(?:[._]\d+)*)?');"),
    "pattern_that_does_not_compile": (
        "a static pattern no engine compiles, read in an assert the caller must meet",
        "site_ids.dart", "_", "siteId_constructor_",
        r"RegExp(r'^(?!__)[A-Za-z0-9_-]{1,128}$');",
        r"RegExp(r'^((?!__)[A-Za-z0-9_-]{1,128}$');"),
    "outcome_checked_without_a_mode": (
        "a checked site's outcome made with a mode that may be absent, then read as present",
        "background_wake_engine.dart", "_", "describeWakeSite",
        "    required WakeMode this.mode,",
        "    required WakeMode? this.mode,"),
    "settled_signal_read_as_failed": (
        "a settled load's signal made with the failed phase, so a failure may carry no error",
        "resume_reload_engine.dart", "ResumeReloadEngine", "noteLoad",
        "  const MainFrameLoadSignal.settled()\n      : phase = MainFrameLoadPhase.settled,",
        "  const MainFrameLoadSignal.settled()\n      : phase = MainFrameLoadPhase.failed,"),
    "reader_starts_past_its_bytes": (
        "the CBOR reader's position starting at 1, so no bound holds it within its bytes",
        "passkey_engine.dart", "_CborReader", "byte",
        "  int _pos = 0;",
        "  int _pos = 1;"),
    "reader_end_that_wraps": (
        "a CBOR take checked by a sum that can wrap past the end of the bytes",
        "passkey_engine.dart", "_CborReader", "take",
        "    if (n < 0 || n > _bytes.length - _pos) {",
        "    if (n < 0 || _pos + n > _bytes.length) {"),
    "bridge_cut_past_its_word": (
        "a bridge line cut past the word its lowercase copy starts with",
        "tor_bridges.dart", "_", "parseTorBridgeLine",
        "  if (lower.startsWith('bridge ')) s = s.substring(7).trim();",
        "  if (lower.startsWith('bridge ')) s = s.substring(8).trim();"),
    "ipv6_asks_too_few_groups": (
        "an IPv6 classifier that asks its caller for seven groups and reads eight",
        "host_resolution.dart", "_", "ipv6PrivateOrLoopback",
        "  assert(g.length == 8, 'an IPv6 address is eight groups');",
        "  assert(g.length == 7, 'an IPv6 address is eight groups');"),
    "fragment_cut_past_its_mark": (
        "a URL cut one past where its fragment mark ends",
        "file_import_document.dart", "FileImportDocument", "withoutFragment",
        "    return i < 0 ? u : u.substring(0, i);",
        "    return i < 0 ? u : u.substring(0, i + 2);"),
    "cosmetic_separator_may_end_at_length": (
        "a cosmetic rule whose closing # may sit past its last unit",
        "filter_list_mask.dart", "_", "scopeCosmetic",
        "  assert(0 <= sharp && sharp < second && second < filter.length,",
        "  assert(0 <= sharp && sharp < second && second <= filter.length,"),
    "name_cut_past_the_shortest": (
        "an activation step's name cut past four characters, longer than tap's",
        "activation_step.dart", "ActivationStep", "get_action",
        "  String get action => '${name[0].toUpperCase()}${name.substring(1)}';",
        "  String get action => '${name[0].toUpperCase()}${name.substring(4)}';"),
    "fingerprint_pair_past_its_end": (
        "a fingerprint cut in pairs whatever its length, past the end of an odd one",
        "trusted_hosts_service.dart", "TrustedHostEntry", "displayed",
        "upper.substring(i, i + 1 < upper.length ? i + 2 : i + 1),",
        "upper.substring(i, i + 2),"),
    "line_takes_a_unit_past_its_break": (
        "a line split that takes one unit past each line break, past the end of the last",
        "filter_list_preparser.dart", "_", "lines",
        "    final next = end < 0 ? content.length : end + 1;",
        "    final next = end < 0 ? content.length : end + 2;"),
    "state_file_of_any_name": (
        "a state file's key cut from any name, not only one ending in .enc",
        "webview_state_secure_storage.dart", "SecureWebViewStateStorage", "keyForFileName",
        "    assert(name.endsWith('.enc'), 'a state file is named for its key');\n",
        ""),
    "enum_case_cast_to_another": (
        "a badge matched as an enum's case taken for a capture badge",
        "site_permission_badges.dart", "_", "isRealDeviceAccess",
        "  GrantBadge.spoofLocation || GrantBadge.backgroundAudio => false,",
        "  GrantBadge.spoofLocation || GrantBadge.backgroundAudio =>\n"
        "    opensRealDevice((badge as CaptureBadge).mode.state),"),
    "narrowed_capture_hides_nothing_else": (
        "a closure given its captured value as non-null still checks what it does with it",
        "external_tor_tiles.dart", "_ExternalTorAddressDialogState", "save",
        "setState(() => _error = error);",
        "setState(() => _error = error.substring(1));"),
}


def planted_safety(dart, config, app, root, outcomes, work):
    """Each of SAFETY_MISTAKES: its method SAFE in [outcomes], the run over
    the unchanged code, and OPEN in a copy of its library with the mistake."""
    lib_root = os.path.join(root, "lib")
    plain = set(plain_dart(lib_root))
    flutter = flutter_compiler(dart, work)

    def one(item):
        name, (why, path, cls, method, old, new, *want) = item
        want = want[0] if want else "OPEN"
        stem = path[:-len(".dart")]
        kind, said = verdict(outcomes.get("%s__%s/%s" % (stem, cls, method),
                                          {"untyped": "not translated"}))
        if kind != "SAFE":
            return "FAIL safety.%s: %s is %s as written: %s" % (name, method, kind, said)
        with open(library_file(root, path)) as f:
            original = f.read()
        if original.count(old) != 1:
            return "FAIL safety.%s: its text is not in %s once" % (name, path)
        one_work = os.path.join(work, name)
        os.makedirs(one_work, exist_ok=True)
        lib = os.path.join(one_work, "engine.dart")
        rel = os.path.relpath(library_file(root, path), lib_root)
        with open(lib, "w") as f:
            f.write(_from_elsewhere(original.replace(old, new), rel))
        with open(os.path.join(one_work, "main.dart"), "w") as f:
            f.write("// ignore: unused_import\nimport 'engine.dart';\n\nvoid main() {}\n")
        dill = os.path.join(one_work, "main.dill")
        failed = compile_kernel(dart, None if rel in plain else flutter, app,
                                os.path.join(one_work, "main.dart"), dill)
        if failed:
            return "FAIL safety.%s: does not compile:\n%s" % (name, failed)
        moved = os.path.join(one_work, "proposals")
        os.makedirs(moved, exist_ok=True)
        mine = os.path.join(PROPOSALS, "%s__%s.mlw" % (stem, cls))
        if os.path.exists(mine):
            shutil.copy(mine, os.path.join(moved, "engine__%s.mlw" % cls))
        planted = safety(dart, config, dill, "file://" + lib,
                         os.path.join(one_work, "methods"), moved)
        key = "engine__%s/%s" % (cls, method)
        kind, said = verdict(planted.get(key, {"untyped": "not translated"}))
        if key not in planted:
            with open(os.path.join(one_work, "methods", "blocked.tsv")) as f:
                why = dict(l.rstrip("\n").split("\t", 1) for l in f if "\t" in l)
            if key in why:
                kind, said = "REFUSED", why[key]
        if kind != want:
            return "FAIL safety.%s (%s): %s is %s: %s" % (name, why, method, kind, said)
        return "  OK   safety.%s caught: %s %s (%s)" % (name, method, kind.lower(), said)

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        results = list(pool.map(one, SAFETY_MISTAKES.items()))
    for line in results:
        if line.startswith("FAIL"):
            sys.exit(line)
        print(line)
    return len(results)


def _from_elsewhere(text, rel):
    """[text], the library at lib/[rel], with each directive's relative URI
    made the package's, so a copy of it compiles from another folder."""
    def absolute(m):
        u = m.group(2)
        if ":" in u:
            return m.group(0)
        return "%s'package:webspace/%s'" % (m.group(1), os.path.normpath(
            os.path.join(os.path.dirname(rel), u)).replace(os.sep, "/"))
    return re.sub(r"(^\s*(?:import|export)\s+|\bif\s*\([^)]*\)\s*)'([^']+)'", absolute, text, flags=re.M)


def proposed(proposals=PROPOSALS):
    """{stem/method: [loop n, ...]} for every method a proposal names."""
    out = {}
    for name in sorted(os.listdir(proposals)) if os.path.isdir(proposals) else []:
        if not name.endswith(".mlw"):
            continue
        with open(os.path.join(proposals, name)) as f:
            for m in re.finditer(r"^\(\*@\s*loop (\w+) (\d+)\s*\*\)", f.read(), re.M):
                out.setdefault("%s/%s" % (name[:-len(".mlw")], m.group(1)),
                               []).append(int(m.group(2)))
    return out


ENSURES = re.compile(r"^\(\*@\s*ensures (\w+) closes ([\w/ ]+?)\s*\*\)\n(.*?)(?=^\(\*@|\Z)",
                     re.M | re.S)


def ensures_proposed(proposals=PROPOSALS):
    """{stem/method: [stem/caller, ...]} for each method a proposal says
    what it returns, with the callers it closes."""
    out = {}
    for name in sorted(os.listdir(proposals)) if os.path.isdir(proposals) else []:
        if not name.endswith(".mlw"):
            continue
        with open(os.path.join(proposals, name)) as f:
            for m in ENSURES.finditer(f.read()):
                out["%s/%s" % (name[:-len(".mlw")], m.group(1))] = m.group(2).split()
    return out


def proposals_close(outcomes):
    """Every method a proposal names proves safe with it: a proposal that
    the prover rejects, or that leaves its method open, is not kept."""
    for method, loops in proposed().items():
        kind, said = verdict(outcomes.get(method, {"untyped": "not translated"}))
        if kind != "SAFE":
            sys.exit("FAIL proposals: %s is %s with the invariants of loops %s: %s"
                     % (method, kind, loops, said))
    ensures = ensures_proposed()
    for method, callers in ensures.items():
        for m in [method] + callers:
            kind, said = verdict(outcomes.get(m, {"untyped": "not translated"}))
            if kind != "SAFE":
                sys.exit("FAIL proposals: %s is %s with what %s returns: %s"
                         % (m, kind, method, said))
    return len(proposed()) + sum(len(c) for c in ensures.values())


def _library(root, stem):
    return APP + os.path.relpath(
        library_file(root, stem.split("__")[0] + ".dart"), os.path.join(root, "lib"))


def _proposals_with(work, stem, text):
    """The proposals, [stem]'s read as [text], in a directory of their own."""
    moved = os.path.join(work, "proposals")
    if os.path.isdir(moved):
        shutil.rmtree(moved)
    shutil.copytree(PROPOSALS, moved)
    with open(os.path.join(moved, stem + ".mlw"), "w") as f:
        f.write(text)
    return moved


def _needed(dart, config, root, dill, work, method, callers):
    """A line for each of [callers] that is open without what [method]
    returns, or one FAIL for the first that is not."""
    stem, name = method.split("/")
    with open(os.path.join(PROPOSALS, stem + ".mlw")) as f:
        original = f.read()
    section = next(m for m in ENSURES.finditer(original) if m.group(1) == name)
    moved = _proposals_with(work, stem, original.replace(section.group(0), ""))
    lines = []
    for library in sorted({_library(root, c.split("/")[0]) for c in callers}):
        outcomes = safety(dart, config, dill, library, os.path.join(work, "methods"), moved)
        for c in callers:
            if _library(root, c.split("/")[0]) != library:
                continue
            kind, said = verdict(outcomes.get(c, {"untyped": "not translated"}))
            if kind != "OPEN":
                return ["FAIL proposals: %s is %s without what %s returns, which it "
                        "does not need: %s" % (c, kind, method, said)]
            lines.append("  OK   %s open without what %s returns (%s)" % (c, method, said))
    return lines


# A proposed ensures said to close a caller that proves safe without it:
# the needed check must refuse it. (why, method, caller)
UNNEEDED_MISTAKES = {
    "host_bounds_for_extract_host": (
        "extractHost reads no index past what slice is given",
        "host_lookup___/hostBounds", "host_lookup___/extractHost"),
}


def ensures_needed(dart, config, root, dill, work):
    """Each caller a proposed ensures says it closes is open without it,
    so no fact is kept that no caller needs; and each of UNNEEDED_MISTAKES
    refused."""
    def one(item):
        method, callers = item
        return _needed(dart, config, root, dill,
                       os.path.join(work, method.replace("/", ".")), method, callers)

    def planted(item):
        name, (why, method, caller) = item
        lines = _needed(dart, config, root, dill, os.path.join(work, "planted", name),
                        method, [caller])
        if not lines[-1].startswith("FAIL"):
            return ["FAIL needed.%s (%s): %s kept as needed" % (name, why, caller)]
        return ["  OK   needed.%s caught: %s" % (name, lines[-1][len("FAIL proposals: "):])]

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        results = [l for ls in pool.map(one, ensures_proposed().items()) for l in ls]
        results += [l for ls in pool.map(planted, UNNEEDED_MISTAKES.items()) for l in ls]
    for line in results:
        if line.startswith("FAIL"):
            sys.exit(line)
        print(line)
    return len(results)


# Mistakes planted in the proposals: an invariant that does not hold must
# leave its method open, so a wrong proposal is never kept.
# (why, stem, method, old, new)
PROPOSAL_MISTAKES = {
    "best_may_reach_k": (
        "the least-used slot found so far may sit past the slots seen",
        "container_color_engine__ContainerColorEngine", "assign",
        "invariant { 0 <= B.t'int best < B.t'int k }",
        "invariant { 0 <= B.t'int best <= B.t'int k }"),
    "counts_one_longer": (
        "an invariant false where the loop starts",
        "container_color_engine__ContainerColorEngine", "assign",
        "    invariant { 1 <= B.t'int k <= B.t'int paletteSize }\n"
        "    invariant { 0 <= B.t'int best < B.t'int k }\n"
        "    invariant { S.length counts = B.t'int paletteSize }",
        "    invariant { 1 <= B.t'int k <= B.t'int paletteSize }\n"
        "    invariant { 0 <= B.t'int best < B.t'int k }\n"
        "    invariant { S.length counts = B.t'int paletteSize + 1 }"),
    "host_ends_before_the_url": (
        "a host never ends where the URL does, as one with no path does",
        "host_lookup___", "hostBounds",
        "B.t'int a <= B.t'int b <= B.t'int (str_length url) end }",
        "B.t'int a <= B.t'int b < B.t'int (str_length url) end }"),
    "brace_always_ahead": (
        "a brace always lies ahead, though with none the text's end is returned",
        "icu_message___Parser", "nextBrace",
        "B.sle result (str_length self.source)",
        "B.slt result (str_length self.source)"),
    "head_end_with_a_byte_to_spare": (
        "the blank line found leaves a byte after it, though it may end the buffer",
        "local_proxy_relay___HeadBuffer", "end_",
        "B.t'int result + 4 <= S.length self.bytes",
        "B.t'int result + 5 <= S.length self.bytes"),
    "batch_starts_within_the_exits": (
        "the next batch starts within the exits, though the last one runs past them",
        "tor_control_link___", "torHasNoExitIn",
        "B.t'int i <= S.length exits + 63",
        "B.t'int i <= S.length exits"),
    "quote_ends_before_the_text": (
        "a quoted string ends before the text does, though its quote may be the last",
        "tor_control___", "unquote",
        "B.slt start e /\\ B.sle e (str_length text)",
        "B.slt start e /\\ B.slt e (str_length text)"),
}


def planted_proposals(dart, config, root, dill, work):
    """Each of PROPOSAL_MISTAKES: its method open with the mistake."""
    def one(item):
        name, (why, stem, method, old, new) = item
        path = os.path.join(PROPOSALS, stem + ".mlw")
        with open(path) as f:
            original = f.read()
        if original.count(old) != 1:
            return "FAIL proposal.%s: its text is not in invariants/%s.mlw once" % (name, stem)
        one_work = os.path.join(work, name)
        moved = _proposals_with(one_work, stem, original.replace(old, new))
        library = _library(root, stem)
        planted = safety(dart, config, dill, library,
                         os.path.join(one_work, "methods"), moved)
        kind, said = verdict(planted.get("%s/%s" % (stem, method),
                                         {"untyped": "not translated"}))
        if kind != "OPEN":
            return "FAIL proposal.%s (%s): %s is %s: %s" % (name, why, method, kind, said)
        return "  OK   proposal.%s caught: %s open (%s)" % (name, method, said)

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        results = list(pool.map(one, PROPOSAL_MISTAKES.items()))
    for line in results:
        if line.startswith("FAIL"):
            sys.exit(line)
        print(line)
    return len(results)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--root", required=True)
    p.add_argument("--sdk", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--dart", required=True)
    p.add_argument("--cache", required=True)
    a = p.parse_args()
    dart = shlex.split(a.dart)
    a.out = os.path.abspath(a.out)
    os.makedirs(a.out, exist_ok=True)
    config = package_config(a.root, a.sdk, a.out)
    global EXTRA, PROVER, CACHE, SALT
    EXTRA, PROVER = prover_config(a.out)
    CACHE = os.path.abspath(a.cache)
    os.makedirs(CACHE, exist_ok=True)
    salt = hashlib.sha256()
    for part in (run(["why3", "--version"]).stdout,
                 open(EXTRA).read(), repr((PROVER, LIMITS, STEPS, Z3_OPTIONS, Z3_BV_OPTIONS)),
                 open(os.path.join(HERE, "dart.mlw")).read()):
        salt.update(part.encode() + b"\0")
    SALT = salt.digest()
    app = os.path.join(a.root, ".dart_tool", "package_config.json")
    proved = caught = 0
    out = why3(os.path.join(HERE, "dart.mlw"))
    library = [r for _, r in RESULT.findall(out)]
    if not library or any(r != "Valid" for r in library):
        sys.exit("FAIL dart.mlw: %s" % out[-2000:])
    caught += starved_why3_refused()
    print("  OK   dart.mlw: %d goals proved" % len(library))
    proved += len(library)
    for engine, (path, cls, spec, mistakes) in ENGINES.items():
        with open(os.path.join(a.root, "lib", path)) as f:
            original = f.read()
        spec = os.path.join(HERE, spec)
        rejection, failed, valid, baseline = prove(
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
                         os.path.join(a.out, engine, name), baseline)

        with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
            outcomes = list(pool.map(planted, mistakes.items()))
        for (name, (breaks, _, _, rejects, fails)), (rejection, failed, _, _) in zip(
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
    engines, translated, methods, dill = coverage(dart, config, app, a.root,
                                                  os.path.join(a.out, "coverage"))
    print("  translator takes %d of %d methods across %d libraries (%s)" % (
        translated, methods, engines, os.path.join(a.out, "coverage", "coverage.txt")))
    outcomes = safety(dart, config, dill, APP,
                      os.path.join(a.out, "safety", "methods"))
    report = os.path.join(a.out, "safety", "safety.txt")
    total, safe, obligations = safety_report(outcomes, report)
    print("  with no contract, %d of %d methods proved safe, %d obligations (%s)" % (
        safe, total, obligations, report))
    vacuous = sorted(n for n, o in outcomes.items() if verdict(o)[0] == "VACUOUS")
    if vacuous:
        sys.exit("FAIL safety: assumptions that contradict each other in %s"
                 % ", ".join(vacuous))
    closed = proposals_close(outcomes)
    print("  proposed loop invariants and returns close %d methods (%s)" % (
        closed, os.path.relpath(PROPOSALS, a.root)))
    caught += planted_safety(dart, config, app, a.root, outcomes,
                             os.path.join(a.out, "safety", "planted"))
    caught += planted_proposals(dart, config, a.root, dill,
                                os.path.join(a.out, "safety", "proposals"))
    caught += ensures_needed(dart, config, a.root, dill,
                             os.path.join(a.out, "safety", "ensures"))
    print("WHY3 proved=%d caught=%d translated=%d safe=%d" % (
        proved, caught, translated, safe))


main()
