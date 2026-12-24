"""Compare Dart test JSONL results without waiving non-golden regressions."""
import json
import sys
from pathlib import Path
from urllib.parse import unquote, urlparse

def results(filename):
    suites, tests, errors, completed = {}, {}, {}, {}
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
        elif kind == "testDone":
            completed[e["testID"]] = e
        elif kind == "done":
            done.append(e)
    assert len(done) == 1, f"{filename}: no unique terminal event"
    assert done[0].get("success") is not None, f"{filename}: interrupted"
    passed, failed = set(), set()
    for tid, e in completed.items():
        if e.get("hidden") or e.get("skipped"):
            # A hidden load error is still a genuine failure.
            assert e["result"] == "success", f"Hidden failure: {tests.get(tid)}"
            continue
        sid, name = tests[tid]
        identity = (suites[sid], name)
        assert identity not in passed | failed, f"Duplicate test: {identity}"
        if e["result"] == "success":
            passed.add(identity)
        else:
            messages = errors.get(tid, [])
            assert messages and all("golden" in m.lower() and "pixel test failed" in m.lower()
                                    for m in messages), f"Non-golden failure: {identity}: {messages}"
            failed.add(identity)
    assert bool(done[0]["success"]) == (not failed), f"{filename}: inconsistent result"
    return passed, failed

def compare(base, current):
    bp, bf = results(base)
    cp, cf = results(current)
    assert len(bp) >= 302 and len(bf) <= 19, f"Unexpected R17 baseline: {len(bp)} pass, {len(bf)} golden failures"
    assert len(cp) >= 303, f"Too few R18 passing tests: {len(cp)}"
    assert (bp | bf) <= (cp | cf), f"Tests missing: {(bp | bf) - (cp | cf)}"
    assert cf <= bf, f"New golden failures: {cf - bf}"
    print(f"Flutter: {len(cp)} passed, {len(cf)} known visual differences; no new failures.")
    for path, name in sorted(cf):
        print(f"  {path}: {name}")

if __name__ == "__main__":
    compare(*sys.argv[1:])
