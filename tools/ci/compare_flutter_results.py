"""Compare Dart test JSONL results without waiving non-golden regressions."""
import json
import re
import sys
from pathlib import Path
from urllib.parse import unquote, urlparse

def results(filename):
    suites, tests, errors, completed, prints = {}, {}, {}, {}, {}
    done = []
    for line in Path(filename).read_text().splitlines():
        if not line.strip().startswith("{"):
            continue
        e = json.loads(line)
        kind = e.get("type")
        if kind == "suite":
            s = e["suite"]
            raw = s["path"]
            path = unquote(urlparse(raw).path) if raw.startswith("file:") else raw
            if "/test/" in path:
                path = "test/" + path.rsplit("/test/", 1)[1]
            suites[s["id"]] = path
        elif kind == "testStart":
            t = e["test"]
            tests[t["id"]] = (t["suiteID"], t["name"])
        elif kind == "error":
            errors.setdefault(e["testID"], []).append(str(e["error"]))
        elif kind == "print":
            prints.setdefault(e["testID"], []).append(str(e["message"]))
        elif kind == "testDone":
            completed[e["testID"]] = e
        elif kind == "done":
            done.append(e)
    assert len(done) == 1, f"{filename}: no unique terminal event"
    assert done[0].get("success") is not None, f"{filename}: interrupted"
    assert set(errors) <= set(completed), f"Uncompleted errored tests: {set(errors)-set(completed)}"
    passed, failed, unexpected = set(), {}, []
    for tid, e in completed.items():
        if e.get("hidden") or e.get("skipped"):
            # A hidden load error is still a genuine failure.
            assert e["result"] == "success" and tid not in errors, f"Hidden failure: {tests.get(tid)}"
            continue
        sid, name = tests[tid]
        identity = (suites[sid], name)
        assert identity not in passed | failed.keys(), f"Duplicate test: {identity}"
        if e["result"] == "success":
            assert tid not in errors, f"Late error after success: {identity}"
            passed.add(identity)
        else:
            messages = errors.get(tid, [])
            # testWidgets may emit several real exceptions, followed by a
            # single summary block. Validate every exception individually.
            # The summary is not a waiver: its count must be exact.
            def pixels(message):
                return re.findall(r'Golden ["\'][^"\'\n]+["\']:\s*Pixel test failed', message, re.I)
            def image_names(message):
                return re.findall(r'Golden ["\']([^"\'\n]+)["\']:\s*Pixel test failed', message, re.I)

            generic = (len(messages) == 1 and messages[0].startswith(
                "Test failed. See exception logs above."))
            console = "\n".join(prints.get(tid, []))
            blocks = re.split(r"EXCEPTION CAUGHT BY [^\n]+", console, flags=re.I)[1:]
            blocks = [re.split(r"\n═{5,}", b, maxsplit=1)[0].strip() for b in blocks]
            summaries, actual = [], []
            unknown = []
            for index, b in enumerate(blocks):
                summary = re.fullmatch(
                    r"(?:The following message was thrown:\s*)?"
                    r"Multiple exceptions \((\d+)\) were detected during the running of the current test,\s*"
                    r"and at least one was\s+unexpected\.", " ".join(b.split()), re.I)
                if summary:
                    summaries.append((index, int(summary.group(1))))
                elif len(pixels(b)) == 1 and "LocalFileComparator.compare" in b:
                    actual.extend(image_names(b))
                else:
                    unknown.append(b[:200])
            if len(actual) == 1:
                count_ok = not summaries
            else:
                count_ok = (len(summaries) == 1 and summaries[0] == (len(blocks)-1, len(actual)))
            is_reported = generic and bool(actual) and not unknown and count_ok
            direct_images = [name for m in messages for name in image_names(m)]
            is_direct = bool(messages) and all(len(pixels(m)) == 1 for m in messages) and not blocks
            ok = ((e["result"] == "failure" and is_direct) or
                  (e["result"] in ("failure", "error") and is_reported))
            if not ok:
                unexpected.append(
                    f"Non-golden failure ({e['result']}, direct={is_direct}, "
                    f"reported={is_reported}, summaries={summaries}, "
                    f"actual={actual}, unknown={unknown}): {identity}: {messages}\n{console[:6000]}")
            else:
                failed[identity] = frozenset(actual if is_reported else direct_images)
    assert not unexpected, "\n".join(unexpected)
    assert bool(done[0]["success"]) == (not failed), f"{filename}: inconsistent result"
    return passed, failed

def compare(base, current):
    bp, bf = results(base)
    cp, cf = results(current)
    assert len(bp) >= 302 and len(bf) <= 19, f"Unexpected R17 baseline: {len(bp)} pass, {len(bf)} golden failures"
    assert len(cp) >= 303, f"Too few R18 passing tests: {len(cp)}"
    assert (bp | bf.keys()) <= (cp | cf.keys()), f"Tests missing: {(bp | bf.keys()) - (cp | cf.keys())}"
    assert cf.keys() <= bf.keys(), f"New golden failures: {cf.keys() - bf.keys()}"
    for identity, images in cf.items():
        assert images <= bf[identity], f"New golden images in {identity}: {images - bf[identity]}"
    print(f"Flutter: {len(cp)} passed, {len(cf)} known visual differences; no new failures.")
    for path, name in sorted(cf):
        print(f"  {path}: {name} ({', '.join(sorted(cf[(path, name)]))})")

if __name__ == "__main__":
    compare(*sys.argv[1:])


