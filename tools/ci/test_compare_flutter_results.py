import json
import tempfile
import unittest
from pathlib import Path
from compare_flutter_results import compare

def write(path, passed=303, failed=("a",), non_golden=False, done=True, skip_load=False, generic=False, mixed=False, late=False, reporter_error=False, comparator=True):
    events = [{"type":"suite", "suite":{"id":0, "path":"file:///var/test/suite.dart"}}]
    for i, name in enumerate([f"pass {n}" for n in range(passed)] + list(failed)):
        events += [{"type":"testStart","test":{"id":i,"suiteID":0,"name":name}}]
        fail = name in failed
        if fail:
            details = "crash" if non_golden else 'Golden "sample.png": Pixel test failed'
            if generic:
                msg = "══╡ EXCEPTION CAUGHT BY FLUTTER TEST FRAMEWORK ╞══\nThe following TestFailure was thrown running a test:\n" + details
                if comparator: msg += "\\n#0      LocalFileComparator.compare (package:flutter_test/src/_goldens_io.dart:108:5)"
                if mixed: msg += "\n══╡ EXCEPTION CAUGHT BY FLUTTER TEST FRAMEWORK ╞══\nUnexpected timer"
                events += [{"type":"print","testID":i,"message":msg}]
                details = "Test failed. See exception logs above.\nThe test description was: " + name
            events += [{"type":"error","testID":i,"error":details}]
        events += [{"type":"testDone","testID":i,"result":("error" if reporter_error else "failure") if fail else "success","hidden":fail and skip_load,"skipped":False}]
    if late: events += [{"type":"error","testID":0,"error":"late error"}]
    if done:
        events += [{"type":"done","success":not failed}]
    path.write_text("\n".join(json.dumps(x) for x in events))

class ComparisonTest(unittest.TestCase):
    def test_baseline_difference_allowed(self):
        with tempfile.TemporaryDirectory() as d:
            b, c = Path(d)/"base", Path(d)/"current"
            write(b, 302); write(c); compare(b,c)
    def test_non_golden_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302);write(c,non_golden=True)
            with self.assertRaises(AssertionError): compare(b,c)
    def test_new_golden_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302);write(c,failed=("b",))
            with self.assertRaises(AssertionError): compare(b,c)
    def test_flutter_generic_with_actual_pixel_failure(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302,generic=True);write(c,generic=True);compare(b,c)
    def test_reporter_error_with_verified_comparator(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302,generic=True,reporter_error=True)
            write(c,generic=True,reporter_error=True)
            compare(b,c)
    def test_reporter_error_without_comparator_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302)
            write(c,generic=True,reporter_error=True,comparator=False)
            with self.assertRaises(AssertionError): compare(b,c)
    def test_reporter_error_with_mixed_exception_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302)
            write(c,generic=True,mixed=True,reporter_error=True)
            with self.assertRaises(AssertionError): compare(b,c)
    def test_generic_without_golden_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302);write(c,generic=True,non_golden=True)
            with self.assertRaises(AssertionError): compare(b,c)
    def test_mixed_framework_failures_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302);write(c,generic=True,mixed=True)
            with self.assertRaises(AssertionError): compare(b,c)
    def test_late_error_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302);write(c,late=True)
            with self.assertRaises(AssertionError): compare(b,c)
    def test_missing_completion_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302);write(c,done=False)
            with self.assertRaises(AssertionError): compare(b,c)
    def test_hidden_load_failure_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            b,c=Path(d)/"base",Path(d)/"current"
            write(b,302);write(c,skip_load=True)
            with self.assertRaises(AssertionError): compare(b,c)

if __name__=="__main__": unittest.main()

