#!/usr/bin/env python3
"""Make one page of the results of programs.py and libraries.py.

    report.py --out DIR [--run-url URL] RESULTS.json ...

Each results file is one platform's, or part of one's: files that name the
same system, machine and SBCL are put together.  DIR gets index.html, and
under logs/ a copy of the logs found beside each results file, which the page
links to.

The page is two tables of the same shape: a program or library to a row, a
platform to a group of columns, and in the group the suite saved as it is and
delivered at each level.  In the first a cell is the share of the suite's
tests that pass, marked when that is not what the undelivered suite does.  In
the second it is the size of the executable, as delivered and compressed.
"""
import argparse, html, json, os, re, shutil, sys

LEVEL_NOTES = {
    1: "what nothing refers to; source locations",
    2: "function names in backtraces, character encodings but UTF-8, Latin-1 and ASCII, character names",
    3: "the compiler",
    4: "the evaluator and macros, the debugger, what CLOS knows of structures' slots",
    5: "CLOS",
}


def slug(platform):
    return re.sub(r"[^a-z0-9]+", "-", ("%(os)s-%(arch)s-sbcl-%(sbcl)s" % platform).lower()).strip("-")


def load(paths):
    """Platforms in the order they are to be shown, each with its entries and
    the directories its logs are in."""
    platforms = {}
    for path in paths:
        with open(path) as f:
            data = json.load(f)
        key = slug(data["platform"])
        platform = platforms.setdefault(key, {"platform": data["platform"], "slug": key,
                                              "levels": data["levels"], "entries": {},
                                              "logs": []})
        platform["entries"].update(data["entries"])
        logs = os.path.join(os.path.dirname(os.path.abspath(path)), "logs")
        if os.path.isdir(logs):
            platform["logs"].append(logs)
    def order(platform):
        described = platform["platform"]
        numbers = [int(n) for n in re.findall(r"\d+", described["sbcl"])[:3]]
        return (described["os"] != "macOS", described["os"], described["arch"], numbers)
    return sorted(platforms.values(), key=order)


def verdict(entry, level):
    """How ENTRY delivered at LEVEL compares with it saved as it is:
    (kind, text for the cell, a sentence)."""
    base = entry["baseline"]
    run = entry["levels"].get(str(level))
    if run is None:
        return "none", "", "Not run."
    if run["status"] != "ok":
        return "bad", "✕", "%s: %s" % (run["status"].capitalize(), run.get("reason", ""))
    counted = "passed" in run and "passed" in base
    if counted:
        share = percent(run["passed"], max(run["total"], base["total"]))
        sentence = "%s of %s pass delivered, %s of %s as saved." % (
            number(run["passed"]), number(run["total"]),
            number(base["passed"]), number(base["total"]))
    else:
        share = "=" if run["same"] else "≠"
        sentence = ("Prints and exits as it does saved." if run["same"] else
                    "Prints or exits otherwise than it does saved (exit %s, saved %s)."
                    % (run.get("exit"), base.get("exit")))
    if run["same"]:
        if run.get("unsteady"):
            sentence += " Not at the first run: this suite does not always do the same."
        return "good", share, sentence
    if counted and (run["passed"], run["total"]) == (base["passed"], base["total"]):
        return "good", share, sentence + " What it prints differs."
    if counted and run["passed"] < base["passed"]:
        return "bad", share, sentence
    if not counted and run.get("exit") != base.get("exit"):
        return "bad", share, sentence
    return "odd", share, sentence


def percent(part, whole):
    if not whole:
        return "–"
    value = 100.0 * part / whole
    # 100 only when it is all of them.
    return "100" if part == whole else ("%d" % min(99, int(value)))


def number(n):
    return "{:,}".format(n)


def megabytes(size):
    return "%.1f" % (size / 1e6) if size else ""


def smaller(size, saved):
    """SIZE as a reduction of SAVED: "-62%"."""
    if not size or not saved:
        return ""
    change = round(100.0 * (size - saved) / saved)
    return ("−%d%%" % -change) if change < 0 else ("+%d%%" % change)


def median(values):
    values = sorted(values)
    if not values:
        return None
    middle = len(values) // 2
    return values[middle] if len(values) % 2 else (values[middle - 1] + values[middle]) / 2.0


def escape(text):
    return html.escape(str(text), quote=True)


def log_link(platform, name, level, kind, have_logs):
    safe = re.sub(r"[^a-z0-9.+-]", "_", name.lower()) if kind == "library" else name.replace(" ", "-")
    relative = "logs/%s/%s-%s" % (platform["slug"], safe, level)
    return relative if have_logs else None


def page(platforms, run_url, have_logs):
    levels = platforms[0]["levels"] if platforms else []
    names = {}
    for platform in platforms:
        for name, entry in platform["entries"].items():
            names.setdefault(name, entry["kind"])
    programs = sorted(name for name, kind in names.items() if kind == "program")
    libraries = sorted(name for name, kind in names.items() if kind == "library")
    tested = [name for name in libraries
              if any(p["entries"].get(name, {}).get("status") == "ok" for p in platforms)]
    untested = [name for name in libraries if name not in tested]

    out = []
    add = out.append
    add(HEAD)
    add('<header class="top"><h1>Delivery status</h1>')
    add('<p class="lede">Programs and the test suites of libraries, each made into an '
        'executable, delivered by <a href="https://github.com/ynadji/polaroid">polaroid</a> '
        'at every level, and run. A number is the share of a suite\'s tests that pass '
        'once it is delivered. It is marked when the suite saved without delivery does '
        'otherwise.</p></header>')

    # The summary: a platform to a row.
    add('<section aria-labelledby="summary-title"><h2 id="summary-title">Suites that behave '
        'as they do undelivered, and the median reduction in size</h2><div class="scroll"><table class="summary"><thead><tr>'
        '<th scope="col">Platform</th>')
    for level in levels:
        add('<th scope="col">Level %d</th>' % level)
    add('<th scope="col">Run</th></tr></thead><tbody>')
    for platform in platforms:
        described = platform["platform"]
        add('<tr><th scope="row"><a href="#%s">%s %s</a><span class="sub">SBCL %s</span></th>'
            % (platform["slug"], escape(described["os"]), escape(described["arch"]),
               escape(described["sbcl"])))
        entries = [e for e in platform["entries"].values() if e["status"] == "ok"]
        for level in levels:
            kinds = [verdict(entry, level)[0] for entry in entries]
            good = kinds.count("good")
            state = "good" if good == len(kinds) and kinds else ("bad" if "bad" in kinds else "odd")
            shrunk = median([100.0 * (1 - entry["levels"][str(level)]["size"]
                                        / float(entry["baseline"]["size"]))
                             for entry in entries
                             if entry["levels"].get(str(level), {}).get("size")
                             and entry["baseline"].get("size")])
            add('<td><span class="pill %s">%d of %d</span>%s</td>'
                % (state, good, len(kinds),
                   '<span class="sub shrunk">%d%% smaller</span>' % round(shrunk)
                   if shrunk is not None else ""))
        add('<td class="sub">polaroid %s, %s</td></tr>'
            % (escape(described.get("polaroid") or "?"), escape(described["date"])))
    add('</tbody></table></div></section>')

    # The table.
    add('<section aria-labelledby="table-title"><h2 id="table-title">'
        'Tests that pass at every level</h2>')
    add('<p class="key"><span class="cell good">100</span> as undelivered '
        '<span class="cell odd">98</span> differs, no fewer pass '
        '<span class="cell bad">71</span> fewer pass, or it fails to deliver or run '
        '<span class="cell good">=</span><span class="cell odd">≠</span> a suite that does not '
        'count its tests prints the same, or not '
        '<span class="cell none">–</span> not tested</p>')
    def head(table_class, anchors):
        add('<div class="scroll"><table class="grid %s"><thead><tr><th scope="col" rowspan="2" '
            'class="name">Suite</th>' % table_class)
        for platform in platforms:
            described = platform["platform"]
            add('<th scope="colgroup" colspan="%d" class="group"%s>%s %s<span class="sub">'
                'SBCL %s</span></th>'
                % (len(levels) + 1, ' id="%s"' % platform["slug"] if anchors else "",
                   escape(described["os"]), escape(described["arch"]),
                   escape(described["sbcl"])))
        add('</tr><tr>')
        for platform in platforms:
            add('<th scope="col" class="lv first" title="Saved as it is, not delivered">'
                'saved</th>')
            for level in levels:
                add('<th scope="col" class="lv" title="Level %d removes %s">%d</th>'
                    % (level, escape(LEVEL_NOTES.get(level, "")), level))
        add('</tr></thead>')

    head("tests", True)

    look = []     # what is worth a look, for the list below

    def rows(title, row_names):
        if not row_names:
            return
        add('<tbody><tr class="band"><th scope="rowgroup" colspan="%d">%s</th></tr>'
            % (1 + len(platforms) * (len(levels) + 1), title))
        for name in row_names:
            add('<tr><th scope="row" class="name">%s</th>' % escape(name))
            for platform in platforms:
                entry = platform["entries"].get(name)
                if entry is None or entry["status"] != "ok":
                    reason = entry["reason"] if entry else "Not run on this platform."
                    add('<td class="cell none first" colspan="%d" title="%s">–</td>'
                        % (len(levels) + 1, escape(reason)))
                    continue
                base = entry["baseline"]
                share = (percent(base["passed"], base["total"]) if "passed" in base else "=")
                add('<td class="cell base first" title="%s">%s</td>'
                    % (escape(("%s of %s tests pass saved as it is."
                               % (number(base["passed"]), number(base["total"])))
                              if "passed" in base else "Runs saved as it is."),
                       share))
                for level in levels:
                    kind, text, sentence = verdict(entry, level)
                    run = entry["levels"].get(str(level), {})
                    notes = sentence
                    if run.get("kept"):
                        notes += " Kept after all: %s." % ", ".join(run["kept"])
                    add('<td class="cell %s" title="%s">%s</td>'
                        % (kind, escape(notes), escape(text)))
                    if kind in ("odd", "bad"):
                        look.append((kind, name, platform, level, entry, run, sentence))
            add('</tr>')
        add('</tbody>')

    rows("Programs", programs)
    rows("Libraries", tested)
    add('</table></div></section>')

    # The same table again, of sizes.
    add('<section aria-labelledby="sizes-title"><div class="bar"><h2 id="sizes-title">'
        'Size of the executable at every level</h2><div class="switches" role="group" '
        'aria-label="What the cells show"><button type="button" class="switch" data-show="change" '
        'aria-pressed="true">Reduction</button><button type="button" class="switch" '
        'data-show="size" aria-pressed="false">MB</button></div></div>')
    add('<p class="key">In each cell, above: the executable as delivered. Below: the same '
        'delivered with <code>:compression t</code>, against the saved one compressed. '
        'The darker the cell, the more is gone. The column <em>saved</em> is in MB.</p>')
    head("sizes", False)

    def size_rows(title, row_names):
        if not row_names:
            return
        add('<tbody><tr class="band"><th scope="rowgroup" colspan="%d">%s</th></tr>'
            % (1 + len(platforms) * (len(levels) + 1), title))
        for name in row_names:
            add('<tr><th scope="row" class="name">%s</th>' % escape(name))
            for platform in platforms:
                entry = platform["entries"].get(name)
                if entry is None or entry["status"] != "ok":
                    add('<td class="cell none first" colspan="%d">–</td>' % (len(levels) + 1))
                    continue
                base = entry["baseline"]

                def pair(run, first):
                    size, packed = run.get("size"), run.get("compressed")
                    if not size:
                        return '<td class="cell none%s">–</td>' % (" first" if first else "")
                    if first:
                        shown = (megabytes(size), megabytes(packed))
                        heat, title = 0.0, "Saved as it is: %s MB" % megabytes(size)
                    else:
                        shown = (smaller(size, base.get("size")),
                                 smaller(packed, base.get("compressed")))
                        heat = max(0.0, 1 - size / float(base["size"]))
                        title = "%s MB delivered, %s MB saved" % (megabytes(size),
                                                                   megabytes(base["size"]))
                    if packed:
                        title += "; compressed, %s MB" % megabytes(packed)
                        if not first and base.get("compressed"):
                            title += " against %s MB" % megabytes(base["compressed"])
                    return ('<td class="cell size%s" style="--heat: %.2f" title="%s" '
                            'data-change="%s" data-change-z="%s" data-size="%s" data-size-z="%s">'
                            '<span class="raw">%s</span><span class="packed">%s</span></td>'
                            % (" first" if first else "", heat, escape(title + "."),
                               escape(shown[0]), escape(shown[1] or ""),
                               megabytes(size), megabytes(packed),
                               escape(shown[0]), escape(shown[1] or "")))

                add(pair(base, True))
                for level in levels:
                    add(pair(entry["levels"].get(str(level), {}), False))
            add('</tr>')
        add('</tbody>')

    size_rows("Programs", programs)
    size_rows("Libraries", tested)
    add('</table></div></section>')

    # What is worth a look.
    add('<section aria-labelledby="look-title"><h2 id="look-title">Worth a look</h2>')
    if not look:
        add('<p class="lede">Nothing: every suite that could be delivered behaves as it '
            'does undelivered.</p>')
    # What fails the same way in many cells is said once.
    together = {}
    for item in look:
        kind, name, platform, level, entry, run, sentence = item
        if run.get("status") != "ok":
            together.setdefault((platform["slug"], sentence), []).append(item)
    for (_, sentence), items in sorted(together.items()):
        if len(items) < 4:
            continue
        look = [item for item in look if item not in items]
        described = items[0][2]["platform"]
        suites = sorted(set(item[1] for item in items))
        levels_hit = sorted(set(item[3] for item in items))
        add('<article class="finding bad"><h3>%d suite%s <span class="at">level%s %s, %s %s, '
            'SBCL %s</span></h3><p>%s</p><p class="sub">%s%s.</p></article>'
            % (len(suites), "" if len(suites) == 1 else "s",
               "" if len(levels_hit) == 1 else "s",
               ", ".join(str(level) for level in levels_hit),
               escape(described["os"]), escape(described["arch"]), escape(described["sbcl"]),
               escape(sentence), escape(", ".join(suites[:14])),
               " and %d more" % (len(suites) - 14) if len(suites) > 14 else ""))
    for kind, name, platform, level, entry, run, sentence in sorted(
            look, key=lambda item: (item[0] != "bad", item[1], item[2]["slug"], item[3])):
        described = platform["platform"]
        add('<article class="finding %s"><h3>%s <span class="at">level %d, %s %s, SBCL %s</span>'
            '</h3><p>%s</p>' % (kind, escape(name), level, escape(described["os"]),
                                escape(described["arch"]), escape(described["sbcl"]),
                                escape(sentence)))
        if run.get("kept"):
            add('<p class="sub">Kept after all: %s.</p>' % escape(", ".join(run["kept"])))
        if run.get("diff"):
            add('<pre>%s</pre>' % escape("\n".join(run["diff"])))
        link = log_link(platform, name, level, entry["kind"], have_logs)
        if link:
            wanted = ([("what delivering it printed", ".build.log")] if run.get("status") != "ok"
                      else [("what it printed", ".out.txt"), ("its errors", ".err.txt"),
                            ("what delivering it printed", ".build.log")])
            add('<p class="sub">Logs: %s</p>' % ", ".join(
                '<a href="%s%s">%s</a>' % (escape(link), ending, label)
                for label, ending in wanted))
        add('</article>')
    add('</section>')

    # What could not be tested.
    if untested:
        add('<section aria-labelledby="untested-title"><h2 id="untested-title">Not tested</h2>'
            '<p class="lede">Libraries whose suites could not be made into a program at '
            'all, on any platform here.</p><div class="scroll"><table class="plain"><tbody>')
        for name in untested:
            reasons = []
            for platform in platforms:
                entry = platform["entries"].get(name)
                if entry and entry.get("reason") and entry["reason"] not in reasons:
                    reasons.append(entry["reason"])
            add('<tr><th scope="row">%s</th><td>%s</td></tr>'
                % (escape(name), escape("; ".join(reasons))))
        add('</tbody></table></div></section>')

    # How to read it.
    add('<section aria-labelledby="how-title"><h2 id="how-title">How this is measured</h2>'
        '<div class="prose">'
        '<p>A library has no entry point, so its suite is given one: a program that does '
        'what <code>asdf:test-system</code> would. It is saved as it is, which is the '
        'column <em>saved</em>, and delivered at each level with nothing but the '
        'level\'s defaults. Two things are added, as a program\'s author would add them. '
        'Symbols the suite finds by name when it is run once beforehand are kept, and so '
        'are docstrings, which a few suites read.</p>'
        '<p>A cell is green when the delivered suite prints what the saved one prints and '
        'exits as it does, or counts the same passes. Timings, addresses and the like are '
        'not compared. A suite that fails some of its tests undelivered is green when it '
        'fails the same ones delivered.</p><ol class="levels">')
    for level in levels:
        add('<li><span class="lvn">Level %d</span> removes %s.</li>'
            % (level, escape(LEVEL_NOTES.get(level, ""))))
    add('</ol><p>Each level also does what the levels below it do. From level 3, the '
        'compiler, the evaluator and CLOS are kept after all in a program seen to use '
        'them; a cell\'s tooltip says so.</p>'
        '<p>Sizes are of the executable file. A suite carries its test framework, ASDF '
        'and Quicklisp with it, so the sizes say what delivery removes from an image of '
        'that kind, not how small a program using the library could be.</p>')
    if run_url:
        add('<p>From <a href="%s">this run</a>.</p>' % escape(run_url))
    add('</div></section>')
    add(TAIL)
    return "\n".join(out)


HEAD = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Polaroid delivery status</title>
<meta name="claude:search" content="A status board for polaroid, a treeshaker for SBCL. A table lists example programs and the test suites of Common Lisp libraries, with columns for each operating system and delivery level from 1 to 5, and in each cell the percentage of tests that still pass after delivery. Coloured cells mark where a delivered suite behaves differently from the undelivered one, and a list below explains each difference. A compatibility matrix or CI dashboard.">
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=IBM+Plex+Mono:wght@400;500&family=IBM+Plex+Sans:wght@400;500;600&display=swap" rel="stylesheet">
<style>
:root {
  /* A dense table first; prose kept to a narrow column around it. */
  --bg: #f2f4f7;
  --surface: #ffffff;
  --ink: #1b2230;
  --muted: #5a6474;
  --line: #d8dde5;
  --accent: #2b55c7;
  --good-bg: #dcf2e3; --good-ink: #14603a;
  --odd-bg: #fcecc2;  --odd-ink: #744e00;
  --bad-bg: #f9d9d4;  --bad-ink: #96200f;
  --none-bg: #e9ecf1; --none-ink: #677183;
  --body: "IBM Plex Sans", "Helvetica Neue", Arial, sans-serif;
  --mono: "IBM Plex Mono", ui-monospace, Menlo, Consolas, monospace;
}
@media (prefers-color-scheme: dark) {
  :root:not([data-theme="light"]) {
    color-scheme: dark;
    --bg: #11151b; --surface: #19202a; --ink: #e5e9ef; --muted: #98a3b3; --line: #2b3441;
    --accent: #93b2ff;
    --good-bg: #133523; --good-ink: #8fe0ae;
    --odd-bg: #3b2e09;  --odd-ink: #f1cd70;
    --bad-bg: #45190f;  --bad-ink: #ffb2a6;
    --none-bg: #212934; --none-ink: #8793a4;
  }
}
:root[data-theme="dark"] {
  color-scheme: dark;
  --bg: #11151b; --surface: #19202a; --ink: #e5e9ef; --muted: #98a3b3; --line: #2b3441;
  --accent: #93b2ff;
  --good-bg: #133523; --good-ink: #8fe0ae;
  --odd-bg: #3b2e09;  --odd-ink: #f1cd70;
  --bad-bg: #45190f;  --bad-ink: #ffb2a6;
  --none-bg: #212934; --none-ink: #8793a4;
}
* { box-sizing: border-box; }
html { -webkit-text-size-adjust: 100%; }
body {
  margin: 0; background: var(--bg); color: var(--ink);
  font: 400 15px/1.5 var(--body);
}
main { max-width: 1180px; margin: 0 auto; padding: 28px 20px 56px; display: grid; gap: 32px; }
main > * { min-width: 0; }
a { color: var(--accent); text-underline-offset: 2px; }
a:focus-visible, button:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
h1 { font: 600 28px/1.2 var(--body); margin: 0 0 8px; text-wrap: balance; }
h2 { font: 600 17px/1.3 var(--body); margin: 0 0 10px; text-wrap: balance; }
h3 { font: 600 15px/1.3 var(--body); margin: 0 0 4px; }
p { margin: 0; }
.lede { max-width: 68ch; color: var(--muted); }
.sub { color: var(--muted); font-size: 13px; }
th .sub { display: block; font-weight: 400; }
.scroll { overflow-x: auto; background: var(--surface); border: 1px solid var(--line); border-radius: 6px; }
table { border-collapse: collapse; font-variant-numeric: tabular-nums; }
th, td { text-align: left; padding: 7px 12px; }
.num { text-align: right; }
.summary { width: 100%; }
.summary th, .summary td { border-bottom: 1px solid var(--line); white-space: nowrap; }
.summary tbody tr:last-child th, .summary tbody tr:last-child td { border-bottom: 0; }
.summary thead th { font-size: 13px; font-weight: 500; color: var(--muted); }
.shrunk { display: block; margin-top: 2px; }
.pill { display: inline-block; padding: 1px 9px; border-radius: 999px; font: 500 13px/1.6 var(--mono); }
.bar { display: flex; flex-wrap: wrap; align-items: baseline; justify-content: space-between; gap: 8px 16px; }
.switch {
  font: 500 13px/1 var(--body); color: var(--accent); background: var(--surface);
  border: 1px solid var(--accent); border-radius: 6px; padding: 7px 12px; cursor: pointer;
}
.switch[aria-pressed="true"] { background: var(--accent); color: var(--surface); }
.switches { display: flex; }
.switches .switch:first-child { border-radius: 6px 0 0 6px; }
.switches .switch:last-child { border-radius: 0 6px 6px 0; border-left: 0; }
.key { display: flex; flex-wrap: wrap; align-items: center; gap: 6px 8px; margin: 0 0 12px; color: var(--muted); font-size: 13px; }
.key .cell { display: inline-block; min-width: 34px; padding: 1px 6px; border-radius: 3px; margin-left: 10px; }
.key .cell:first-child, .key .cell + .cell { margin-left: 0; }
.grid th, .grid td { padding: 0; }
.grid thead th { background: var(--surface); }
.grid .group { padding: 8px 10px 4px; border-left: 2px solid var(--line); font-weight: 600; white-space: nowrap; }
.grid .lv { padding: 2px 0 6px; text-align: center; font: 500 12px/1.4 var(--mono); color: var(--muted); border-bottom: 1px solid var(--line); min-width: 44px; }
.grid .first { border-left: 2px solid var(--line); }
.grid .name {
  position: sticky; left: 0; z-index: 1; background: var(--surface);
  padding: 5px 16px 5px 12px; font-weight: 500; white-space: nowrap; vertical-align: middle;
}
.grid thead .name { vertical-align: bottom; padding-bottom: 6px; font-size: 13px; color: var(--muted); border-bottom: 1px solid var(--line); }
.grid .band th { padding: 12px 12px 4px; font-size: 12px; font-weight: 600; letter-spacing: 0.06em; text-transform: uppercase; color: var(--muted); background: var(--surface); position: sticky; left: 0; }
.grid tbody tr:not(.band) > * { border-top: 1px solid var(--bg); }
.cell { text-align: center; font: 500 13px/1 var(--mono); padding: 8px 4px; min-width: 44px; }
.grid td.cell { padding: 8px 4px; }
.good { background: var(--good-bg); color: var(--good-ink); }
.odd  { background: var(--odd-bg);  color: var(--odd-ink);  box-shadow: inset 0 -3px 0 var(--odd-ink); }
.bad  { background: var(--bad-bg);  color: var(--bad-ink);  box-shadow: inset 0 0 0 2px var(--bad-ink); }
.none { background: var(--none-bg); color: var(--none-ink); }
.base { background: transparent; color: var(--ink); }
.pill.odd, .pill.bad { box-shadow: none; }
.size { background: color-mix(in srgb, var(--accent) calc(var(--heat, 0) * 42%), transparent); color: var(--ink); }
.grid td.size { padding: 5px 4px; min-width: 52px; }
.size .raw, .size .packed { display: block; line-height: 1.35; }
.size .packed { font-weight: 400; font-size: 12px; color: var(--muted); }
.key code { font-size: 12px; }
.finding { background: var(--surface); border: 1px solid var(--line); border-left: 4px solid var(--odd-ink); border-radius: 6px; padding: 12px 16px; display: grid; gap: 6px; margin-bottom: 10px; box-shadow: none; color: var(--ink); }
.finding.bad { border-left-color: var(--bad-ink); }
.finding .at { font-weight: 400; color: var(--muted); margin-left: 6px; }
pre { margin: 0; padding: 10px 12px; background: var(--bg); border-radius: 4px; overflow-x: auto; font: 400 12px/1.5 var(--mono); }
code { font: 400 0.92em var(--mono); }
.plain { width: 100%; }
.plain th { white-space: nowrap; font-weight: 500; vertical-align: top; }
.plain th, .plain td { border-bottom: 1px solid var(--line); }
.plain tr:last-child th, .plain tr:last-child td { border-bottom: 0; }
.plain td { color: var(--muted); }
.prose { max-width: 68ch; display: grid; gap: 10px; }
.levels { margin: 0; padding: 0; list-style: none; display: grid; gap: 4px; }
.lvn { font: 500 13px var(--mono); margin-right: 6px; }
</style>
</head>
<body>
<main>"""

TAIL = """</main>
<script>
// What the cells of the second table show: how much smaller, or how large.
(function () {
  var buttons = document.querySelectorAll(".switches .switch");
  var cells = document.querySelectorAll(".sizes td.size:not(.first)");
  buttons.forEach(function (button) {
    button.addEventListener("click", function () {
      var show = button.dataset.show;
      buttons.forEach(function (other) {
        other.setAttribute("aria-pressed", String(other === button));
      });
      cells.forEach(function (cell) {
        cell.querySelector(".raw").textContent = cell.dataset[show];
        cell.querySelector(".packed").textContent = cell.dataset[show + "Z"];
      });
    });
  });
})();
</script>
</body>
</html>
"""


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True)
    parser.add_argument("--run-url")
    parser.add_argument("results", nargs="+")
    arguments = parser.parse_args()
    platforms = load(arguments.results)
    os.makedirs(arguments.out, exist_ok=True)
    have_logs = False
    for platform in platforms:
        for logs in platform["logs"]:
            target = os.path.join(arguments.out, "logs", platform["slug"])
            os.makedirs(target, exist_ok=True)
            for name in os.listdir(logs):
                shutil.copy2(os.path.join(logs, name), os.path.join(target, name))
                have_logs = True
    with open(os.path.join(arguments.out, "index.html"), "w") as f:
        f.write(page(platforms, arguments.run_url, have_logs))
    with open(os.path.join(arguments.out, "results.json"), "w") as f:
        json.dump([{"platform": p["platform"], "levels": p["levels"], "entries": p["entries"]}
                   for p in platforms], f, indent=1, sort_keys=True)
    print("wrote %s" % os.path.join(arguments.out, "index.html"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
