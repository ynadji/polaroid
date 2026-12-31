#!/usr/bin/env python3
"""Deliver the test suites of libraries at each level and compare every
delivered suite with the same suite saved without delivery.

    libraries.py [--out DIR] [--sbcl COMMAND] [--levels 1,2,3,4,5]
                 [--install] [--shard I/N] [SYSTEM ...]

Without systems named, the ones listed in libraries.txt are tried.  For each,
library-tests.lisp is run to train, to save the suite as it is, and to deliver
it at each level; see that file.  DIR gets results.json (common.py says what
is in it) and, under logs/, what every build and run printed.

A library is "untested" when its suite cannot be made into a program at all:
it has none ASDF knows of, something it needs is missing, or it does not
load.  --install lets Quicklisp fetch what is missing.
"""
import argparse, os, re, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "library-tests.lisp")
BUILD_TIMEOUT = 900
RUN_TIMEOUT = 600


def listed():
    with open(os.path.join(HERE, "libraries.txt")) as f:
        return [line.split("#")[0].strip() for line in f if line.split("#")[0].strip()]


def lisp(sbcl, system, level, out, record, install, log, compression=False):
    """Run library-tests.lisp; what it printed, or None if it ran out of time."""
    env = dict(os.environ, SYSTEM=system, LEVEL=str(level), OUT=out, RECORD=record,
               INSTALL="1" if install else "0", COMPRESSION="1" if compression else "0")
    try:
        done = subprocess.run(sbcl + ["--non-interactive", "--load", SCRIPT], env=env,
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=BUILD_TIMEOUT, cwd=HERE)
    except subprocess.TimeoutExpired:
        return None, None
    text = done.stdout.decode("utf-8", "replace")
    with open(log, "w") as f:
        f.write(text[-300000:])
    return done.returncode, text


def untested(text):
    """Why a suite could not be made into a program, in a few words."""
    if text is None:
        return "building it ran out of time"
    if "performs nothing for TEST-OP" in text:
        return "its system definition has no tests to run"
    missing = re.search(r'Component "?([^\s"]+)"? not found(?:, required by\s+#<SYSTEM "([^"]+)">)?', text)
    if missing:
        return "needs %s, which is not installed" % missing.group(1).split("::")[-1].strip(":").lower()
    missing = re.search(r'System "([^"]+)" not found', text)
    if missing:
        return "needs %s, which Quicklisp does not have" % missing.group(1)
    return common.why(text)


def one(sbcl, system, levels, out_dir, install, compress):
    safe = re.sub(r"[^a-z0-9.+-]", "_", system.lower())
    work = os.path.join(out_dir, "work")
    logs = os.path.join(out_dir, "logs")
    os.makedirs(work, exist_ok=True)
    os.makedirs(logs, exist_ok=True)
    record = os.path.join(work, safe + ".record")
    for stale in (record,):
        if os.path.exists(stale):
            os.remove(stale)
    entry = {"kind": "library"}

    status, text = lisp(sbcl, system, "train", "", record, install,
                        os.path.join(logs, safe + "-train.log"))
    if status != 0 or not os.path.exists(record):
        entry.update(status="untested", reason=untested(text))
        return entry

    # How long a delivered suite is given: far longer than it took saved as
    # it is, so that one that hangs does not hold everything up for long.
    patience = {}
    binaries = {}
    saved = {}

    def agrees(run, text, binary):
        """Compare RUN with the suite saved as it is.  Suites that start
        threads or watch the clock do not behave the same twice, so one that
        differs is given two more goes, and then the saved one is, before the
        difference is believed."""
        common.compare(run, text, saved["run"], saved["text"])
        if run["same"]:
            return True
        for again in range(2):
            other, other_text = common.run_binary([binary], HERE, patience["seconds"])
            if other["status"] == "ok":
                common.compare(other, other_text, saved["run"], saved["text"])
                if other["same"]:
                    run.update(other, unsteady=True)
                    run.pop("diff", None)
                    return True
        for again in range(2):
            other, other_text = common.run_binary([binaries[0]], HERE, RUN_TIMEOUT)
            if other["status"] == "ok" and other.get("exit") == run.get("exit") \
               and common.normal(other_text) == common.normal(text):
                run.update(same=True, unsteady=True)
                run.pop("diff", None)
                return True
        return False

    def build_and_run(level):
        binary = os.path.join(work, "%s-%s" % (safe, level))
        if os.path.exists(binary):
            os.remove(binary)
        base = os.path.join(logs, "%s-%s" % (safe, level))
        status, log = lisp(sbcl, system, level, binary, record, install, base + ".build.log")
        if not os.path.exists(binary):
            if log is None:
                return {"status": "timeout", "reason": "delivering it ran out of time"}, ""
            return {"status": "not delivered", "reason": common.why(log)}, ""
        size = os.path.getsize(binary)
        run, text = common.run_binary([binary], HERE, patience.get("seconds", RUN_TIMEOUT), base)
        run["size"] = size
        kept = common.kept_notes(log or "")
        if kept:
            run["kept"] = kept
        if level == 0:
            # Kept for now: see AGREES below.
            binaries[0] = binary + ".kept"
            os.rename(binary, binaries[0])
        else:
            if run["status"] == "ok":
                agrees(run, text, binary)
            os.remove(binary)
        if compress:
            # Once more, compressed, for how large that is.
            lisp(sbcl, system, level, binary, record, install, base + ".compressed.log",
                 compression=True)
            if os.path.exists(binary):
                run["compressed"] = os.path.getsize(binary)
                os.remove(binary)
        return run, text

    baseline, baseline_text = build_and_run(0)
    if baseline["status"] != "ok":
        if binaries.get(0) and os.path.exists(binaries[0]):
            os.remove(binaries[0])
        entry.update(status="untested",
                     reason="could not be saved as a program: " + baseline.get("reason", "?"))
        return entry
    entry.update(status="ok", baseline=baseline, levels={})
    patience["seconds"] = min(RUN_TIMEOUT, max(120, int(5 * baseline.get("seconds", 0))))
    saved.update(run=baseline, text=baseline_text)
    for level in levels:
        run, text = build_and_run(level)
        entry["levels"][str(level)] = run
    if binaries.get(0) and os.path.exists(binaries[0]):
        os.remove(binaries[0])
    return entry


def describe(name, entry, levels):
    if entry["status"] != "ok":
        return "%-22s untested: %s" % (name, entry["reason"])
    cells = []
    for level in levels:
        run = entry["levels"][str(level)]
        if run["status"] != "ok":
            cells.append(run["status"])
        elif "passed" in run:
            cells.append("%d/%d%s" % (run["passed"], run["total"], "" if run["same"] else "*"))
        else:
            cells.append("same" if run["same"] else "differs")
    base = entry["baseline"]
    return "%-22s as saved %s | %s" % (
        name, ("%d/%d" % (base["passed"], base["total"])) if "passed" in base else "ran",
        "  ".join(cells))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default=os.path.join(common.ROOT, "build", "status", "libraries"))
    parser.add_argument("--sbcl")
    parser.add_argument("--levels", default=",".join(str(level) for level in common.LEVELS))
    parser.add_argument("--install", action="store_true")
    parser.add_argument("--shard", default="1/1")
    parser.add_argument("systems", nargs="*")
    arguments = parser.parse_args()
    sbcl = common.sbcl_command(arguments.sbcl)
    levels = [int(level) for level in arguments.levels.split(",")]
    systems = arguments.systems or listed()
    index, count = (int(n) for n in arguments.shard.split("/"))
    systems = [system for number, system in enumerate(systems) if number % count == index - 1]
    arguments.out = os.path.abspath(arguments.out)
    os.makedirs(arguments.out, exist_ok=True)
    described = common.describe_platform(sbcl)
    compress = common.can_compress(sbcl)
    entries = {}
    for system in systems:
        start = time.time()
        entries[system] = one(sbcl, system, levels, arguments.out, arguments.install, compress)
        print("%s  (%d s)" % (describe(system, entries[system], levels), time.time() - start),
              flush=True)
        common.write_results(os.path.join(arguments.out, "results.json"), described, entries)
    return 0


if __name__ == "__main__":
    sys.exit(main())
