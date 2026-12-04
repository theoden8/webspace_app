#!/usr/bin/env python3
"""What a run's coverage says once TLC has recovered it from a checkpoint.

A recovered run counts only the actions it takes after the checkpoint: an
action taken only before it reads 0, and the footprint gate would call a
pair no world takes that one did. TLC's counters run from a segment's start
and only grow, and it prints a report in the same loop that writes a
checkpoint, so a report printed after a checkpoint completed counts every
action taken before that checkpoint. Each segment a restart cut short hands
on the last whole report it printed after its last completed checkpoint, and
the run's log is its own last report followed by those it was handed.

  carry <segment.out> <carried>     before a recovery: exit 0 and append
                                    what the segment hands on, or exit 1
                                    when its checkpoint cannot be trusted
                                    (it printed no whole report after it)
  assemble <segment.out> <carried> <out>
                                    as a run ends: its log, its earlier
                                    reports dropped, the carried ones after
  --marker                          the line before the carried reports
  --self-test                       plants each mistake and fails unless
                                    every one is caught
"""

import os
import sys

START = "The coverage statistics at"
# TLC ends a report with a note over two lines.
END = "End of statistics"
NOTE = ("End of statistics (please note that for performance reasons large models\n",
        "are best checked with coverage and cost statistics disabled).\n")
DONE = "Checkpointing completed at"
CARRIED = "Coverage carried from a run a restart cut short"


def reports(lines):
    """Each whole coverage report: (first line, line after its last)."""
    out, start = [], None
    for i, line in enumerate(lines):
        if line.startswith(START):
            start = i
        elif line.startswith(END) and start is not None:
            end = i + 1
            if line == NOTE[0] and lines[end:end + 1] == [NOTE[1]]:
                end += 1
            out.append((start, end))
            start = None
    return out


def handed_on(lines, plant=None):
    """The lines a cut-short segment hands on: [] when it completed no
    checkpoint (the one recovered is an earlier segment's, whose report was
    handed on then), None when it completed one and printed no whole report
    after it."""
    done = [i for i, line in enumerate(lines) if line.startswith(DONE)]
    if not done:
        return []
    whole = reports(lines)
    if plant != "before":
        whole = [r for r in whole if r[0] > done[-1]]
    if not whole:
        return None
    a, b = whole[0] if plant == "first" else whole[-1]
    return lines[a:b]


def assembled(lines, carried, plant=None):
    """A run's log: every line but its earlier reports, then the carried."""
    whole = reports(lines)
    drop = whole if plant == "drop" else whole[:-1]
    keep = [l for i, l in enumerate(lines)
            if not any(a <= i < b for a, b in drop)]
    if carried and plant != "uncarried":
        keep += [CARRIED + "\n"] + carried
    return keep


def read(path):
    if not os.path.exists(path):
        return []
    with open(path, errors="replace") as f:
        return f.readlines()


def block(**taken):
    return (["%s 2026-01-01 00:00:00\n" % START]
            + ["<%s line 1, col 1 to line 1, col 1 of module M>: %d:%d\n"
               % (name, n, n) for name, n in sorted(taken.items())]
            + list(NOTE))


def taken(lines):
    """The actions the reports in [lines] count at least once, as the
    footprint gate reads them."""
    out = set()
    for line in lines:
        if line.startswith("<") and ">: " in line:
            if int(line.rsplit(":", 1)[1]) > 0:
                out.add(line[1:].split(" ", 1)[0])
    return out


def scenario(plant=None):
    """Early is taken only before the first segment's last checkpoint, Mid
    only after it, Late only once the run is recovered: the run's log must
    count all three."""
    head = (["Progress\n"] + block(Early=0) + [DONE + " (1)\n"]
            + block(Early=1) + ["Checkpointing of run\n", DONE + " (2)\n"])
    cut = block(Early=1)[:2]
    seg1 = head + block(Early=1) + block(Early=1, Mid=1) + cut
    seg2 = (["Starting recovery from checkpoint\n"] + block(Early=0)
            + block(Late=1))
    carried = handed_on(seg1, plant)
    if carried is None:
        return None
    if handed_on(head + cut, plant) is not None:
        return set()
    if handed_on(["Progress\n"] + block(Early=1)) != []:
        return set()
    return taken(assembled(seg2, carried, plant))


WHOLE = {"Early", "Mid", "Late"}


def self_test():
    if scenario() != WHOLE:
        print("FAIL: coverage_carry: a recovered run's log does not count"
              " what its segments took: %s" % scenario())
        return 1
    for plant in ("before", "first", "drop", "uncarried"):
        if scenario(plant) == WHOLE:
            print("FAIL: coverage_carry: planted %s is not caught" % plant)
            return 1
    print("OK   coverage_carry: a recovered run counts what its cut-short"
          " segments took (planted: before, first, drop, uncarried)")
    return 0


def main(argv):
    if argv == ["--self-test"]:
        return self_test()
    if argv == ["--marker"]:
        print(CARRIED)
        return 0
    if len(argv) == 3 and argv[0] == "carry":
        lines = handed_on(read(argv[1]))
        if lines is None:
            return 1
        with open(argv[2], "a") as f:
            f.writelines(lines)
        return 0
    if len(argv) == 4 and argv[0] == "assemble":
        out = assembled(read(argv[1]), read(argv[2]))
        tmp = argv[3] + ".tmp"
        with open(tmp, "w") as f:
            f.writelines(out)
        os.replace(tmp, argv[3])
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
