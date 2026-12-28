#!/usr/bin/env python3
"""Compares a speech recogniser with others on the same recordings, through the aligner.

  bench.py FIXTURES OUT --listen build/macosx/listen     listens to the recordings first
  bench.py FIXTURES OUT --heard DIRECTORY                uses DIRECTORY/<set>.json, for another recogniser

It opens no window and downloads nothing. A set whose speech model isn't installed is left out and named.
Running it again goes on where it stopped. FIXTURES holds
  recordings.json  [{"name", "language", "book", "files": [...], "verdict", "wrong": [other books]}]
  truth.tsv        set, section, first byte of the word, file, milliseconds, word: times from an independent model
  audio/<set>/ and books/
"""
import argparse, collections, json, os, statistics, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument("fixtures")
parser.add_argument("out")
source = parser.add_mutually_exclusive_group(required=True)
source.add_argument("--listen")
source.add_argument("--heard")
parser.add_argument("--booktool", default=os.path.join(HERE, "../../build/booktool"))
parser.add_argument("--only", help="names of sets, with commas between them")
args = parser.parse_args()
at = lambda *p: os.path.join(args.fixtures, *p)
os.makedirs(args.out, exist_ok=True)


def tool(*command):
    return subprocess.run([args.booktool, *command], check=True, capture_output=True, text=True).stdout


def align(book, heard, sync):
    """The verdict and agreement, and the words with their times."""
    first = next(l for l in tool("align", at("books", book), heard, sync).splitlines() if " words timed, " in l)
    rows = [l.split("\t") for l in tool("timed", at("books", book), sync).splitlines()]
    return first.split("match ")[1].split(",")[0], int(first.rsplit(" ", 1)[1].rstrip("%")), rows


def share(values, part):
    return sorted(values)[min(len(values) - 1, int(len(values) * part))]


truth = collections.defaultdict(list)
with open(at("truth.tsv"), encoding="utf-8") as f:
    for line in f:
        name, section, start, file, ms, _ = line.rstrip("\n").split("\t")
        truth[name].append((int(section), int(start), file, float(ms)))

report, every, bad = [], [], []
for s in json.load(open(at("recordings.json"), encoding="utf-8")):
    name = s["name"]
    if args.only and name not in args.only.split(","):
        continue
    heard = os.path.join(args.heard or args.out, name + ".json")
    if args.listen:
        log = heard + ".speed.tsv"
        with open(log, "a", encoding="utf-8") as f:
            code = subprocess.run([args.listen, s["language"], heard, *(at("audio", name, a) for a in s["files"])], stdout=f).returncode
        if code in (3, 4):
            print(f"{name}: left out, see the message above", file=sys.stderr)
            report.append({"set": name, "left_out": code})
            continue
        if code:
            bad.append(f"{name}: listening failed with code {code}")
            continue
    tracks = json.load(open(heard, encoding="utf-8"))["tracks"]
    sync = os.path.join(args.out, name + ".sync")
    verdict, agreement, rows = align(s["book"], heard, sync)
    times = {(int(r[0]), int(r[1])): (tracks[int(r[3])]["name"], int(r[4])) for r in rows}
    here = [t for t in truth[name] if t[2] in s["files"]]
    errors = [times[t[:2]][1] - t[3] for t in here if t[:2] in times and times[t[:2]][0] == t[2]]
    row = {"set": name, "hours": round(sum(t["duration"] for t in tracks) / 3.6e6, 2), "heard": sum(len(t["words"]) for t in tracks), "timed": len(rows),
           "verdict": verdict, "agreement": agreement, "checked": len(here), "checked_without_time": len(here) - len(errors)}
    if errors:
        off = [abs(e) for e in errors]
        every += off
        row.update(bias=round(statistics.median(errors)), median=round(statistics.median(off)), p95=round(share(off, .95)), p99=round(share(off, .99)),
                   worst=round(max(off)), over_half_a_second=sum(o > 500 for o in off))
    if args.listen:
        speed = [l.split("\t") for l in open(log, encoding="utf-8") if not l.startswith("file\t")]
        taken = sum(float(l[2]) for l in speed)
        row.update(times_real_time=round(sum(float(l[1]) for l in speed) / max(taken, .001), 1), heat=sorted({l[5].strip() for l in speed}))
    if verdict != s["verdict"]:
        bad.append(f"{name}: verdict {verdict}, expected {s['verdict']}")
    for other in s.get("wrong", []):
        verdict = align(other, heard, sync + ".wrong")[0]
        row.setdefault("wrong_books", {})[other] = verdict
        if verdict != "none":
            bad.append(f"{name} against {other}: verdict {verdict}, expected none")
    report.append(row)
    print(json.dumps(row, ensure_ascii=False), flush=True)

if every:
    print(f"all: {len(every)} words checked, median {statistics.median(every):.0f} ms, 95% {share(every, .95):.0f}, 99% {share(every, .99):.0f}, worst {max(every):.0f}")
json.dump(report, open(os.path.join(args.out, "report.json"), "w", encoding="utf-8"), indent=1, ensure_ascii=False)
for b in bad:
    print("WRONG", b)
sys.exit(1 if bad else 0)
