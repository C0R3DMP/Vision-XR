import json
import tempfile
import unittest
from pathlib import Path
from compare_flutter_results import compare

def write(path, passed=303, failed=("a",), non_golden=False, done=True, skip_load=False):
    events = [{"type":"suite", "suite":{"id":0, "path":"file:///var/test/suite.dart"}}]
    for i, name in enumerate([f"pass {n}" for n in range(passed)] + list(failed)):
        events += [{"type":"testStart","test":{"id":i,"suiteID":0,"name":name}}]
        fail = name in failed
        if fail:
            events += [{"type":"error","testID":i,"error":"crash" if non_golden else 'Golden "sample.png": Pixel test failed'}]
        events += [{"type":"testDone","testID":i,"result":"failure" if fail else "success","hidden":fail and skip_load,"skipped":False}]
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
