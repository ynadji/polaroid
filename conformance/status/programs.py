#!/usr/bin/env python3
"""Deliver the example programs at each level and check every delivered one
as the same program saved without delivery is checked.

    programs.py [--out DIR] [--sbcl COMMAND] [--levels 1,2,3,4,5]

The programs are hello-world, which has to say hello; one that defines
classes, methods and functions as it runs (examples/dynamic.lisp); one that
goes where only SBCL's runtime and assembly routines call
(examples/kernel.lisp); and the core utilities, put through
conformance/coreutils_suite.py.  DIR gets results.json (common.py
says what is in it) and, under logs/, what every build and check printed.
"""
import argparse, os, subprocess, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common

BUILD_TIMEOUT = 900
CHECK_TIMEOUT = 900


def hello_check(binary):
    # One case: it prints the line and leaves with status 0.
    return [sys.executable, "-c",
            "import subprocess, sys\n"
            "done = subprocess.run([sys.argv[1]], capture_output=True)\n"
            "good = done.returncode == 0 and done.stdout == b'Hello, world!\\n'\n"
            "sys.stdout.write(done.stdout.decode('utf-8', 'replace'))\n"
            "print('1 cases, %d passed, %d failed' % (good, not good))\n"
            "sys.exit(0 if good else 1)\n",
            binary]


DYNAMIC = """a slot read by a function compiled now: 2
a class with accessors, defined now: 7
a method defined by a function compiled before: 6
a method defined now: 5
a structure defined now: 1.5d0
"""


KERNEL = """each kind of number, negated: (-3 -1000000000000000000000000000000 -1/3 -1.5 -2.5d0)
numbers of different kinds, compared: ((T T NIL NIL NIL) (NIL NIL T T NIL) (NIL T NIL T T))
numbers of different kinds, combined: (3000000000000000000000000000001/3 2999999999999999999999999999999/3 1000000000000000000000000000000/3 3.5 -0.5 3.0)
five thousand random numbers: T
five thousand random floats: T
logarithm, exponential and square root: T
a float printed and read back: T
a type error found by a trap: T
a call to a function that is not there: T
a division by zero: T
running out of stack: T
a hook run after a collection: T
a hash table with a lock: 1
arithmetic in another thread: -5/2
"""


def lines_check(binary, lines):
    # A case to a line of what it has to print.
    return [sys.executable, "-c",
            "import subprocess, sys\n"
            "wanted = sys.argv[2].splitlines()\n"
            "done = subprocess.run([sys.argv[1]], capture_output=True)\n"
            "printed = done.stdout.decode('utf-8', 'replace')\n"
            "sys.stdout.write(printed)\n"
            "sys.stdout.write(done.stderr.decode('utf-8', 'replace')[:2000])\n"
            "good = sum(line in printed.splitlines() for line in wanted)\n"
            "print('%d cases, %d passed, %d failed' % (len(wanted), good, len(wanted) - good))\n"
            "sys.exit(0 if good == len(wanted) else 1)\n",
            binary, lines]


PROGRAMS = [
    {"name": "hello-world",
     "script": "examples/hello.lisp",
     "compression": {"HELLO_COMPRESSION": "1"},
     "baseline": {"HELLO_SHAKE": "0"},
     "level": lambda level: {"HELLO_LEVEL": str(level)},
     "check": hello_check},
    {"name": "run-time definitions",
     "script": "examples/dynamic.lisp",
     "compression": {"DYNAMIC_COMPRESSION": "1"},
     "baseline": {"DYNAMIC_SHAKE": "0"},
     "level": lambda level: {"DYNAMIC_LEVEL": str(level)},
     "check": lambda binary: lines_check(binary, DYNAMIC)},
    {"name": "kernel calls",
     "script": "examples/kernel.lisp",
     "compression": {"KERNEL_COMPRESSION": "1"},
     "baseline": {"KERNEL_SHAKE": "0"},
     "level": lambda level: {"KERNEL_LEVEL": str(level)},
     "check": lambda binary: lines_check(binary, KERNEL)},
    {"name": "core utilities",
     "script": "examples/coreutils/deliver.lisp",
     "compression": {"LCU_COMPRESSION": "1"},
     "baseline": {"LCU_SHAKE": "0"},
     "level": lambda level: {"LCU_LEVEL": str(level)},
     "check": lambda binary: [sys.executable,
                              os.path.join(common.ROOT, "conformance", "coreutils_suite.py"),
                              binary]},
]


def one(sbcl, program, levels, out_dir, compress):
    safe = program["name"].replace(" ", "-")
    work = os.path.join(out_dir, "work")
    logs = os.path.join(out_dir, "logs")
    os.makedirs(work, exist_ok=True)
    os.makedirs(logs, exist_ok=True)

    def build_and_check(level, settings):
        binary = os.path.join(work, "%s-%s" % (safe, level))
        if os.path.exists(binary):
            os.remove(binary)
        base = os.path.join(logs, "%s-%s" % (safe, level))
        try:
            done = subprocess.run(sbcl + ["--non-interactive", "--load", program["script"]],
                                  env=dict(os.environ, OUT=binary, **settings),
                                  stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, timeout=BUILD_TIMEOUT,
                                  cwd=common.ROOT)
            log = done.stdout.decode("utf-8", "replace")
        except subprocess.TimeoutExpired:
            return {"status": "timeout", "reason": "delivering it ran out of time"}, ""
        with open(base + ".build.log", "w") as f:
            f.write(log[-300000:])
        if not os.path.exists(binary):
            return {"status": "not delivered", "reason": common.why(log)}, ""
        size = os.path.getsize(binary)
        run, text = common.run_binary(program["check"](binary), common.ROOT, CHECK_TIMEOUT, base)
        run["size"] = size
        kept = common.kept_notes(log)
        if kept:
            run["kept"] = kept
        os.remove(binary)
        if compress:
            # Once more, compressed, for how large that is.
            try:
                subprocess.run(sbcl + ["--non-interactive", "--load", program["script"]],
                               env=dict(os.environ, OUT=binary, **settings,
                                        **program["compression"]),
                               stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, timeout=BUILD_TIMEOUT, cwd=common.ROOT)
            except subprocess.TimeoutExpired:
                pass
            if os.path.exists(binary):
                run["compressed"] = os.path.getsize(binary)
                os.remove(binary)
        return run, text

    entry = {"kind": "program"}
    baseline, baseline_text = build_and_check(0, program["baseline"])
    if baseline["status"] != "ok":
        entry.update(status="untested",
                     reason="could not be saved as a program: " + baseline.get("reason", "?"))
        return entry
    entry.update(status="ok", baseline=baseline, levels={})
    for level in levels:
        run, text = build_and_check(level, program["level"](level))
        if run["status"] == "ok":
            common.compare(run, text, baseline, baseline_text)
        entry["levels"][str(level)] = run
    return entry


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default=os.path.join(common.ROOT, "build", "status", "programs"))
    parser.add_argument("--sbcl")
    parser.add_argument("--levels", default=",".join(str(level) for level in common.LEVELS))
    arguments = parser.parse_args()
    sbcl = common.sbcl_command(arguments.sbcl)
    levels = [int(level) for level in arguments.levels.split(",")]
    arguments.out = os.path.abspath(arguments.out)
    os.makedirs(arguments.out, exist_ok=True)
    described = common.describe_platform(sbcl)
    compress = common.can_compress(sbcl)
    entries = {}
    failed = False
    for program in PROGRAMS:
        entry = one(sbcl, program, levels, arguments.out, compress)
        entries[program["name"]] = entry
        if entry["status"] != "ok":
            failed = True
            print("%-16s %s" % (program["name"], entry["reason"]), flush=True)
        else:
            cells = []
            for level in levels:
                run = entry["levels"][str(level)]
                good = (run["status"] == "ok" and run.get("passed") == entry["baseline"].get("passed")
                        and run.get("total") == entry["baseline"].get("total"))
                failed = failed or not good
                cells.append("%s %.1f MB" % (
                    ("%d/%d" % (run["passed"], run["total"])) if "passed" in run else run["status"],
                    run.get("size", 0) / 1e6))
            base = entry["baseline"]
            print("%-16s as saved %s %.1f MB | %s" % (
                program["name"], "%d/%d" % (base.get("passed", 0), base.get("total", 0)),
                base["size"] / 1e6, "  ".join(cells)), flush=True)
        common.write_results(os.path.join(arguments.out, "results.json"), described, entries)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
