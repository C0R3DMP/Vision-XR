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
    passed, failed = set(), set()
    for tid, e in completed.items():
        if e.get("hidden") or e.get("skipped"):
            # A hidden load error is still a genuine failure.
            assert e["result"] == "success" and tid not in errors, f"Hidden failure: {tests.get(tid)}"
            continue
        sid, name = tests[tid]
        identity = (suites[sid], name)
        assert identity not in passed | failed, f"Duplicate test: {identity}"
        if e["result"] == "success":
            assert tid not in errors, f"Late error after success: {identity}"
            passed.add(identity)
        else:
            messages = errors.get(tid, [])
            # Flutter testWidgets often reports a generic TestFailure through
            # the Dart error event; the actual assertion is printed in the
            # same test's console event. Never waive the generic error alone.
            def pixel_failure(message):
                return bool(re.search(r'Golden ["\'][^"\'\n]+["\']:\s*Pixel test failed', message, re.I))
            generic = (len(messages) == 1 and messages[0].startswith(
                "Test failed. See exception logs above."))
            is_direct = bool(messages) and all(pixel_failure(m) for m in messages)
            console = "\n".join(prints.get(tid, []))
            blocks = re.split(r"EXCEPTION CAUGHT BY [^\n]+", console, flags=re.I)[1:]
            is_reported = (generic and bool(blocks)
                           and all(pixel_failure(b) for b in blocks)
                           and not re.search(r"multiple exceptions", console, re.I))
            # Flutter's widget binding reports the generic assertion as
            # either 'failure' or 'error', depending on reporter version.
            # Only the actual pixel diagnostic from this test qualifies.
            if e["result"] == "error" and is_reported:
                is_reported = all("LocalFileComparator.compare" in b for b in blocks)
            assert ((e["result"] == "failure" and (is_direct or is_reported))
                    or (e["result"] == "error" and is_reported)), (
                f"Non-golden failure ({e['result']}, direct={is_direct}, "
                f"reported={is_reported}): {identity}: {messages}\n{console[:1600]}")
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

