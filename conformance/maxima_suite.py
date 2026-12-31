#!/usr/bin/env python3
"""Check a delivered Maxima against a reference build of it.

    maxima_suite.py BINARY --ref REFERENCE [--bench] [--testsuite]

Each case is a batch of Maxima input given to both programs; what they print
must be the same.  --testsuite also runs Maxima's own test suite in BINARY
and prints its verdict, which takes some minutes.
"""
import os, subprocess, sys, tempfile, time

CASES = [
    ("arithmetic", "1+1; 2^100; 100!; 1/3+1/6; float(1/7); 17.5*2; mod(2^61-1, 1000); gcd(12345678, 87654321);"),
    ("bigfloat", "fpprec:60$ bfloat(%pi); bfloat(%e); bfloat(sqrt(2)); bfloat(sin(1));"),
    ("simplify", "expand((x+y)^6); factor(x^8-1); ratsimp((x^2-1)/(x-1)); trigsimp(sin(x)^2+cos(x)^2); radcan(sqrt(x^2*y)/sqrt(y)); partfrac(1/(x^3-x), x);"),
    ("calculus", "diff(sin(x)*exp(x^2), x, 2); integrate(x^2*sin(x), x); integrate(1/(1+x^2), x, 0, inf); integrate(exp(-x^2), x, minf, inf); limit(sin(x)/x, x, 0); taylor(log(1+x), x, 0, 6);"),
    ("sums", "sum(k^2, k, 1, n), simpsum; sum(1/k^2, k, 1, inf), simpsum; product(k, k, 1, 10); makelist(binomial(10,k), k, 0, 10);"),
    ("solve", "solve(x^2-5*x+6=0, x); solve([x+y=3, x-y=1], [x,y]); solve(x^3-1=0, x); allroots(x^5-x+1); find_root(cos(x)=x, x, 0, 1); linsolve([2*x+3*y=7, x-y=1], [x,y]);"),
    ("matrices", "m: matrix([1,2,3],[4,5,6],[7,8,10])$ determinant(m); invert(m); m.m; transpose(m); eigenvalues(matrix([2,1],[1,2])); charpoly(m, t), expand; rank(m);"),
    ("ode", "ode2('diff(y,x)+y=x, y, x); ode2('diff(y,x,2)+y=0, y, x); desolve('diff(f(x),x)=f(x), f(x));"),
    ("number theory", "primep(2^31-1); factor(2^64+1); next_prime(10^12); divisors(360); totient(1000); ifactors(123456789);"),
    ("lists", "l: makelist(i^2, i, 1, 12)$ apply(\"+\", l); map(lambda([x], x+1), l); sublist(l, evenp); sort([3,1,4,1,5,9,2,6], \">\"); reverse(l); lreduce(max, l);"),
    ("functions", "f(x) := if x < 2 then 1 else x*f(x-1)$ f(20); g(n) := block([s:0], for i:1 thru n do s:s+i^3, s)$ g(100); h[n] := if n < 2 then n else h[n-1]+h[n-2]$ h[80];"),
    ("strings", "s: \"Hello, Maxima\"$ slength(s); supcase(s); sreverse(s); ssearch(\"Max\", s); concat(\"a\", 1, b); string(x^2+1); printf(false, \"~5,2f and ~d\", 3.14159, 42);"),
    ("translate", "f(x) := x^3 + 2*x$ translate(f)$ f(7); g(x) := block([s:0], for i:1 thru x do s:s+i, s)$ compile(g)$ g(1000);"),
    ("lisp escape", ":lisp (format t \"~a ~a~%\" (+ 1 2) (reverse (list 1 2 3)))\n:lisp (defun $twice (x) (mul 2 x))\ntwice(21);"),
    ("errors", "errcatch(1/0); errcatch(error(\"my own\")); is(equal(1,1)); errcatch(solve(1=0, x));"),
    ("share lisp", "load(\"lsquares\")$ lsquares_estimates(matrix([1,1],[2,3],[3,5]), [x,y], y=a*x+b, [a,b]);"),
    ("share distrib", "load(\"distrib\")$ float(cdf_normal(1.96, 0, 1)); mean_binomial(10, 1/4); quantile_student_t(0.975, 10);"),
    ("share descriptive", "load(\"descriptive\")$ mean([1,2,3,4,10]); float(std([1,2,3,4,10])); median([5,3,1,4,2]);"),
    ("share linearalgebra", "load(\"linearalgebra\")$ nullspace(matrix([1,2],[2,4])); lu_factor(matrix([4,3],[6,3])); dotproduct(matrix([1],[2]), matrix([3],[4]));"),
    ("special functions", "gamma(1/2); float(gamma(0.3)); bessel_j(0, 1.5); float(zeta(3)); erf(0.5); float(expintegral_ei(1));"),
    ("polynomials", "gcd(x^4-1, x^6-1); resultant(x^2+a, x^3+b, x); quotient(x^5+1, x^2+x+1); gfactor(x^2+1); factor(x^4+4);"),
    ("display", "display2d:false$ expand((a+b)^4); integrate(1/(x^4+1), x); tex(sqrt(x^2+1)/y);"),
]

BENCH = [
    ("startup", "1;"),
    ("expand and factor", "p: expand((x+y+z+1)^45)$ length(p); f: factor(p)$ length(f);"),
    ("integrate", "for i:1 thru 60 do integrate(x^i*exp(x)*sin(x), x)$ 1;"),
    ("bigfloat pi", "fpprec:200000$ bfloat(%pi)$ 1;"),
    ("recursion", "f(n) := if n < 2 then n else f(n-1)+f(n-2)$ f(25);"),
    ("load a share package", "load(\"lsquares\")$ load(\"distrib\")$ load(\"linearalgebra\")$ 1;"),
]

def run(binary, text, tmp, timeout=600):
    env = dict(os.environ, MAXIMA_USERDIR=tmp, LC_ALL="C")
    env.pop("MAXIMA_PREFIX", None)
    p = subprocess.run([binary, "--very-quiet", "--batch-string=" + text], cwd=tmp, env=env,
                       stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout)
    return p.returncode, p.stdout.decode(errors="replace")

def main():
    binary = os.path.abspath(sys.argv[1])
    ref = os.path.abspath(sys.argv[sys.argv.index("--ref") + 1])
    failed = 0
    with tempfile.TemporaryDirectory() as tmp:
        for name, text in CASES:
            want = run(ref, text, tmp)
            got = run(binary, text, tmp)
            if got != want:
                failed += 1
                print("FAIL %s: exit %d/%d" % (name, got[0], want[0]))
                w, g = want[1].splitlines(), got[1].splitlines()
                for index in range(max(len(w), len(g))):
                    a = w[index] if index < len(w) else "(nothing)"
                    b = g[index] if index < len(g) else "(nothing)"
                    if a != b:
                        print("  reference: %s\n  delivered: %s" % (a[:150], b[:150]))
                        break
        if "--bench" in sys.argv:
            for name, text in BENCH:
                best = None
                for _ in range(3 if name == "startup" else 1):
                    start = time.time()
                    run(binary, text, tmp)
                    elapsed = time.time() - start
                    best = elapsed if best is None else min(best, elapsed)
                print("bench %-20s %.3fs" % (name, best))
        if "--testsuite" in sys.argv:
            start = time.time()
            status, out = run(binary, "run_testsuite(display_known_bugs=false);", tmp, timeout=7200)
            lines = [l for l in out.splitlines() if l.strip()]
            print("testsuite: exit %d after %.0fs" % (status, time.time() - start))
            for line in lines[-12:]:
                print("  " + line[:160])
    print("%d cases, %d passed, %d failed" % (len(CASES), len(CASES) - failed, failed))
    return 1 if failed else 0

if __name__ == "__main__":
    sys.exit(main())
