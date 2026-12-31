"""What the status scripts share: how a run is described, how its output is
made comparable, and how test counts are read out of it.

A results file is JSON:

    {"platform": {"os": ..., "arch": ..., "sbcl": ..., "polaroid": ..., "date": ...},
     "levels": [1, 2, 3, 4, 5],
     "entries": {NAME: ENTRY, ...}}

An ENTRY is one row of the table, a program or a library:

    {"kind": "program" | "library",
     "status": "ok" | "untested",   and with "untested", "reason": ...
     "baseline": RUN,               the program saved as it is, not delivered
     "levels": {"1": RUN, ...}}

and a RUN is

    {"status": "ok" | "not delivered" | "timeout",
     "reason": ...,                 unless "ok"
     "size": bytes, "exit": status, "seconds": ...,
     "compressed": bytes,           the size of the same, saved compressed
     "passed": n, "total": n,       when the output says
     "same": true | false,          as the baseline, for a level
     "unsteady": true,              if that took more than one run to see
     "kept": [...],                 what polaroid kept after all
     "diff": [...]}                 the first lines that differ
"""
import datetime, difflib, json, os, platform, re, shlex, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LEVELS = [1, 2, 3, 4, 5]


def sbcl_command(given=None):
    """The command that starts SBCL, as a list."""
    return shlex.split(given or os.environ.get("SBCL") or "sbcl")


def describe_platform(sbcl):
    try:
        version = subprocess.run(
            sbcl + ["--non-interactive", "--eval",
                    "(progn (terpri) (princ (lisp-implementation-version)) (terpri))"],
            stdin=subprocess.DEVNULL, capture_output=True, timeout=120
        ).stdout.decode("utf-8", "replace").strip().splitlines()[-1].strip()
    except Exception:
        version = "?"
    try:
        commit = subprocess.run(["git", "-C", ROOT, "rev-parse", "--short", "HEAD"],
                                capture_output=True).stdout.decode().strip()
        # A tree with changes not yet committed is not that commit.
        if commit and subprocess.run(["git", "-C", ROOT, "status", "--porcelain"],
                                     capture_output=True).stdout.strip():
            commit += " with changes"
    except Exception:
        commit = ""
    system = {"Darwin": "macOS"}.get(platform.system(), platform.system())
    machine = {"aarch64": "arm64", "AMD64": "x86-64", "x86_64": "x86-64"}.get(
        platform.machine(), platform.machine())
    return {"os": system, "arch": machine, "sbcl": version, "polaroid": commit,
            "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")}


def can_compress(sbcl):
    """Whether this SBCL was built to save compressed images."""
    try:
        said = subprocess.run(
            sbcl + ["--non-interactive", "--eval",
                    "(progn (terpri) (princ (if (member :sb-core-compression *features*) "
                    "\"compresses\" \"does-not\")) (terpri))"],
            stdin=subprocess.DEVNULL, capture_output=True, timeout=120
        ).stdout.decode("utf-8", "replace")
    except Exception:
        return False
    return "compresses" in said


def normal(text):
    """TEXT as lines, without what differs between two runs of one program:
    timings, addresses, the dots of randomised tests, gensym counters."""
    text = re.sub(r"Evaluation took:\n(  .*\n)+", "", text)
    text = re.sub(r"\b[0-9]+\.[0-9]{3,}\b", "<t>", text)
    text = re.sub(r"[0-9]+(\.[0-9]+)? ?(s|sec|seconds|ms)\b", "<t>", text)
    text = re.sub(r"\{[0-9A-F]{8,}\}", "{addr}", text)
    text = re.sub(r"\b[0-9A-F]{8,16}: [0-9A-F]{16}", "ADDR: WORD", text)
    text = re.sub(r"0x[0-9a-fA-F]+", "0xADDR", text)
    text = re.sub(r"#:([A-Z-]+)[0-9]+", r"#:\1N", text)
    text = re.sub(r"\.{4,}", "....", text)
    return [line.rstrip() for line in text.splitlines() if line.strip()]


def first_differences(reference, delivered, limit=12):
    lines = list(difflib.unified_diff(normal(reference), normal(delivered),
                                      "as saved", "delivered", lineterm="", n=0))[2:]
    return [line[:200] for line in lines[:limit]]


def _all(pattern, text):
    return [int(n) for n in re.findall(pattern, text, re.M)]


def tally(text):
    """(passed, total) as the test framework that printed TEXT reports them,
    summed over the suites it ran, or None if no framework known here did."""
    # FiveAM: " Did 12 checks.\n    Pass: 12 (100%)", once a suite run.
    totals = _all(r"Did (\d+) checks?\.", text)
    if totals:
        return sum(_all(r"Did \d+ checks?\.\s+Pass: (\d+)", text)), sum(totals)
    # Parachute: "Passed:    12", "Failed:     0", "Skipped:    0".
    passed, failed = _all(r"^\s*Passed:\s+(\d+)\s*$", text), _all(r"^\s*Failed:\s+(\d+)\s*$", text)
    if passed and failed:
        return sum(passed), sum(passed) + sum(failed)
    # RT and its descendants: "Doing 9 pending tests of 9 tests total." and
    # then "No tests failed." or "2 out of 9 total tests failed: ...".
    totals = _all(r"Doing \d+ pending tests? of (\d+) tests? total", text)
    if totals:
        return sum(totals) - sum(_all(r"(\d+) out of \d+ total tests failed", text)), sum(totals)
    # lisp-unit and lisp-unit2.
    match = re.search(r"\|\s*(\d+) assertions total\s*\n\s*\|\s*(\d+) passed", text)
    if match:
        return int(match.group(2)), int(match.group(1))
    match = re.search(r"(\d+) assertions passed, (\d+) failed", text)
    if match:
        return int(match.group(1)), int(match.group(1)) + int(match.group(2))
    # Stefil and Fiasco: "#<test-run: 9 tests, 152 assertions, 0 failures".
    match = re.search(r"(\d+) tests?, (\d+) assertions?, (\d+) failures?", text)
    if match:
        return int(match.group(2)) - int(match.group(3)), int(match.group(2))
    # 1am: "Success: 4 tests, 38 checks."
    match = re.search(r"Success: (\d+) tests?, (\d+) checks?\.", text)
    if match:
        return int(match.group(2)), int(match.group(2))
    # Prove and Rove.
    match = re.search(r"× (\d+) of (\d+) tests? failed", text)
    if match:
        return int(match.group(2)) - int(match.group(1)), int(match.group(2))
    match = re.search(r"✓ (\d+) tests? completed", text)
    if match:
        return int(match.group(1)), int(match.group(1))
    # Our own suites: "101 cases, 101 passed, 0 failed".
    match = re.search(r"(\d+) cases, (\d+) passed, (\d+) failed", text)
    if match:
        return int(match.group(2)), int(match.group(1))
    return None


def kept_notes(log):
    """What polaroid said it kept after all, from a delivery's log."""
    return [line.split("polaroid: kept ", 1)[1].split(":")[0]
            for line in log.splitlines() if "polaroid: kept " in line]


def why(log):
    """The line of LOG that best says what went wrong."""
    noise = r"(compiling file|wrote |compilation (finished|aborted|unit)|caught \d+ |in: |\d+: )"
    lines = [line.strip(" ;") for line in log.splitlines()]
    lines = [line for line in lines if line and not re.match(noise, line)]
    for wanted in (r"performs nothing",
                   r'Symbol "[^"]+" not found in the \S+ package',
                   r"Component .* not found|not found, required by",
                   r"Cannot deliver",
                   r"^Unhandled ",
                   r"[Ee]rror"):
        for number, line in enumerate(lines):
            if not re.search(wanted, line):
                continue
            if line.startswith("Unhandled"):
                # The condition's own words follow the line or two that
                # name its type and the thread.
                for later in lines[number + 1:number + 5]:
                    if "thread" not in later.lower() and not later.startswith("{"):
                        return later[:240]
            return line[:240]
    return (lines[-1][:240] if lines else "no output")


def run_binary(argv, cwd, timeout, log_base=None):
    """Run ARGV; a RUN with status, exit, seconds, and the text it printed."""
    import time
    start = time.time()
    try:
        done = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True,
                              timeout=timeout, cwd=cwd)
    except subprocess.TimeoutExpired:
        return {"status": "timeout", "reason": "still running after %d s" % timeout}, ""
    text = done.stdout.decode("utf-8", "replace")
    errors = done.stderr.decode("utf-8", "replace")
    if log_base:
        with open(log_base + ".out.txt", "w") as f:
            f.write(text[-200000:])
        with open(log_base + ".err.txt", "w") as f:
            f.write(errors[-50000:])
    run = {"status": "ok", "exit": done.returncode, "seconds": round(time.time() - start, 2)}
    counts = tally(text)
    if counts:
        run["passed"], run["total"] = counts
    return run, text


def compare(run, text, baseline, baseline_text):
    """Say in RUN how it compares with BASELINE."""
    run["same"] = (run.get("exit") == baseline.get("exit")
                   and normal(text) == normal(baseline_text))
    if not run["same"]:
        run["diff"] = first_differences(baseline_text, text)
    return run


def write_results(path, platform_description, entries):
    with open(path, "w") as f:
        json.dump({"platform": platform_description, "levels": LEVELS, "entries": entries},
                  f, indent=1, sort_keys=True)
        f.write("\n")
