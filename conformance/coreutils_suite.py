#!/usr/bin/env python3
"""Check a delivered `lcu` against the system's own tools.

    coreutils_suite.py BINARY [--bench]

Each case runs one tool twice, as `BINARY tool args` and as the system's
`tool args` under LC_ALL=C, on the same input, and compares what they print
and how they exit.  The data is made here, the same every time.
"""
import os, subprocess, sys, tempfile, time, random

def make_data(tmp):
    random.seed(7)
    words = ("alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu "
             "nu xi omicron pi rho sigma tau upsilon phi chi psi omega").split()
    with open(os.path.join(tmp, "words.txt"), "w") as f:
        for i in range(400):
            f.write(" ".join(random.choice(words) for _ in range(random.randint(0, 9))) + "\n")
    with open(os.path.join(tmp, "numbers.txt"), "w") as f:
        for i in range(300):
            f.write("%d\n" % random.randint(-500, 500))
    with open(os.path.join(tmp, "table.tsv"), "w") as f:
        for i in range(250):
            f.write("\t".join([random.choice(words), str(random.randint(1, 99)),
                               random.choice(["tcp", "udp", "icmp"]),
                               "10.0.%d.%d" % (random.randint(0, 3), random.randint(1, 254))]) + "\n")
    with open(os.path.join(tmp, "repeats.txt"), "w") as f:
        for i in range(200):
            f.write(random.choice(words[:5]) + "\n")
    with open(os.path.join(tmp, "no-newline.txt"), "w") as f:
        f.write("first\nsecond\nlast without a newline")
    with open(os.path.join(tmp, "bytes.bin"), "wb") as f:
        f.write(bytes(random.randint(0, 255) for _ in range(5000)))
    open(os.path.join(tmp, "empty.txt"), "w").close()

CASES = []
def case(tool, args, stdin=None):
    CASES.append((tool, args, stdin))

for f in ["words.txt", "no-newline.txt", "empty.txt", "bytes.bin"]:
    case("cat", [f])
case("cat", ["words.txt", "numbers.txt"])
case("cat", ["-n", "words.txt"])
case("cat", [], stdin="table.tsv")
case("cat", ["-"], stdin="bytes.bin")
case("cat", ["missing.txt"])
for opts in [[], ["-l"], ["-w"], ["-c"], ["-lw"], ["-l", "-c"]]:
    case("wc", opts + ["words.txt"])
case("wc", ["words.txt", "numbers.txt", "table.tsv"])
case("wc", [], stdin="words.txt")
case("wc", ["bytes.bin"])
case("wc", ["no-newline.txt"])
case("wc", ["empty.txt"])
case("head", ["words.txt"])
case("head", ["-n", "3", "numbers.txt"])
case("head", ["-n3", "numbers.txt"])
case("head", ["-n", "2", "words.txt", "numbers.txt"])
case("head", ["-n", "5"], stdin="table.tsv")
case("head", ["-n", "10", "no-newline.txt"])
case("tail", ["words.txt"])
case("tail", ["-n", "3", "numbers.txt"])
case("tail", ["-n", "1000", "numbers.txt"])
case("tail", ["-n", "4"], stdin="table.tsv")
case("sort", ["words.txt"])
case("sort", ["-r", "words.txt"])
case("sort", ["-n", "numbers.txt"])
case("sort", ["-rn", "numbers.txt"])
case("sort", ["-u", "repeats.txt"])
case("sort", ["-n", "-u", "numbers.txt"])
case("sort", [], stdin="repeats.txt")
case("sort", ["repeats.txt", "words.txt"])
case("uniq", ["repeats.txt"])
case("uniq", ["-c", "repeats.txt"])
case("uniq", ["-d", "repeats.txt"])
case("uniq", [], stdin="numbers.txt")
case("cut", ["-f", "2", "table.tsv"])
case("cut", ["-f", "1,3", "table.tsv"])
case("cut", ["-f", "2-", "table.tsv"])
case("cut", ["-f", "-2", "table.tsv"])
case("cut", ["-d", ".", "-f", "2-3", "table.tsv"])
case("cut", ["-d", " ", "-f", "2", "words.txt"])
case("cut", ["-s", "-d", " ", "-f", "2", "words.txt"])
case("cut", ["-c", "1-5", "words.txt"])
case("cut", ["-c", "3,7-9,20-", "words.txt"])
case("cut", ["-f", "3"], stdin="table.tsv")
case("tr", ["a-z", "A-Z"], stdin="words.txt")
case("tr", ["-d", "aeiou"], stdin="words.txt")
case("tr", [" ", "\\n"], stdin="words.txt")
case("tr", ["\\t", ","], stdin="table.tsv")
case("tr", ["abc", "x"], stdin="words.txt")
case("seq", ["10"])
case("seq", ["3", "8"])
case("seq", ["1", "3", "20"])
case("seq", ["10", "-2", "1"])
for p in ["/usr/lib/libc.dylib", "file.txt", "/", "/usr/", "a/b/c/", "//x//"]:
    case("basename", [p])
    case("dirname", [p])
case("basename", ["/usr/lib/libc.dylib", ".dylib"])
case("basename", ["archive.tar.gz", ".gz"])
case("echo", ["hello", "world"])
case("echo", ["-n", "no newline"])
case("echo", [])
case("nl", ["words.txt"])
case("nl", [], stdin="numbers.txt")
case("rev", ["words.txt"])
case("rev", [], stdin="table.tsv")
case("grep", ["alpha", "words.txt"])
case("grep", ["-c", "alpha", "words.txt"])
case("grep", ["-n", "omega", "words.txt"])
case("grep", ["-v", "a", "words.txt"])
case("grep", ["-i", "ALPHA", "words.txt"])
case("grep", ["-c", "udp", "table.tsv", "words.txt"])
case("grep", ["tcp", "table.tsv", "words.txt"])
case("grep", ["nothing matches this", "words.txt"])
case("grep", ["-F", "10.0.1.", "table.tsv"])
case("grep", ["udp"], stdin="table.tsv")
case("true", [])
case("false", [])
case("tee", ["{tmp}/tee-out.txt"], stdin="words.txt")

# Pipelines of our own tools, checked against the same pipeline of the system's.
PIPELINES = [
    [("cut", ["-f", "3", "table.tsv"]), ("sort", []), ("uniq", ["-c"]), ("sort", ["-rn"])],
    [("cat", ["words.txt"]), ("tr", [" ", "\\n"]), ("sort", []), ("uniq", ["-c"]), ("sort", ["-rn"]), ("head", ["-n", "5"])],
    [("seq", ["1", "200"]), ("grep", ["7"]), ("wc", ["-l"])],
    [("grep", ["-v", "tcp", "table.tsv"]), ("cut", ["-f", "1,2"]), ("sort", ["-u"]), ("tail", ["-n", "7"])],
    [("seq", ["100000"]), ("head", ["-n", "3"])],
]

def run(argv, cwd, stdin_path=None):
    data = open(os.path.join(cwd, stdin_path), "rb").read() if stdin_path else b""
    env = dict(os.environ, LC_ALL="C")
    p = subprocess.run(argv, cwd=cwd, input=data, capture_output=True, env=env, timeout=60)
    return p.returncode, p.stdout

def run_pipeline(stages, prefix, cwd):
    env = dict(os.environ, LC_ALL="C")
    data = b""
    for index, (tool, args) in enumerate(stages):
        p = subprocess.run(prefix(tool) + args, cwd=cwd, input=data, capture_output=True, env=env, timeout=60)
        data = p.stdout
    return data

def main():
    binary = os.path.abspath(sys.argv[1])
    bench = "--bench" in sys.argv
    failed = 0
    total = 0
    with tempfile.TemporaryDirectory() as tmp:
        make_data(tmp)
        for tool, args, stdin in CASES:
            args = [a.replace("{tmp}", tmp) for a in args]
            total += 1
            ours = run([binary, tool] + args, tmp, stdin)
            theirs = run([tool] + args, tmp, stdin)
            # Only whether a tool failed is compared, not with which status.
            if ours[1] != theirs[1] or (ours[0] == 0) != (theirs[0] == 0):
                failed += 1
                print("FAIL %s %s%s: exit %d/%d, %d/%d bytes" %
                      (tool, " ".join(args), " < " + stdin if stdin else "",
                       ours[0], theirs[0], len(ours[1]), len(theirs[1])))
        for stages in PIPELINES:
            total += 1
            ours = run_pipeline(stages, lambda tool: [binary, tool], tmp)
            theirs = run_pipeline(stages, lambda tool: [tool], tmp)
            if ours != theirs:
                failed += 1
                print("FAIL pipeline %s" % " | ".join(t for t, _ in stages))
        # Called through a link named for the tool.
        total += 1
        link = os.path.join(tmp, "wc")
        os.symlink(binary, link)
        if run([link, "-l", "words.txt"], tmp) != run(["wc", "-l", "words.txt"], tmp):
            failed += 1
            print("FAIL called as wc through a link")
        if bench:
            big = os.path.join(tmp, "big.txt")
            with open(big, "w") as f:
                for i in range(400000):
                    f.write("line %d of the big file with some words in it\n" % (i * 7919 % 400000))
            for label, argv in [("startup (true)", ["true"]),
                                ("cat 18MB", ["cat", big]),
                                ("wc 18MB", ["wc", big]),
                                ("sort 400k lines", ["sort", big]),
                                ("grep 18MB", ["grep", "-c", "of the big", big]),
                                ("cut 18MB", ["cut", "-d", " ", "-f", "2", big])]:
                best = None
                for _ in range(3):
                    start = time.time()
                    subprocess.run([binary] + argv, stdout=subprocess.DEVNULL)
                    elapsed = time.time() - start
                    best = elapsed if best is None else min(best, elapsed)
                print("bench %-22s %.3fs" % (label, best))
    print("%d cases, %d passed, %d failed" % (total, total - failed, failed))
    return 1 if failed else 0

if __name__ == "__main__":
    sys.exit(main())
