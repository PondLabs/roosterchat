import json
import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("ci") / "finish_macos_release.sh"

# Stands in for gh: answers from state.json, applying the --jq filter with
# jq, writes down what it was told to do, and moves to the next attempt's
# jobs on a re-run.
FAKE_GH = r"""#!/usr/bin/env python3
import json, os, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
state = json.load(open(here + "/state.json"))
args = sys.argv[1:]
def answer(value):
    jq = args[args.index("--jq") + 1]
    sys.stdout.write(subprocess.run(["jq", "-r", jq], input=json.dumps(value), text=True, capture_output=True, check=True).stdout)
if args[0] == "api":
    answer({"jobs": state["attempts"][0]})
elif args[:2] == ["run", "list"]:
    answer([{"databaseId": state["newest"]}])
elif args[:2] == ["run", "view"]:
    answer({"status": "completed"})
else:
    state["did"].append(" ".join(args))
    if args[:2] == ["run", "rerun"] and len(state["attempts"]) > 1:
        state["attempts"].pop(0)
    json.dump(state, open(here + "/state.json", "w"))
"""


def job(name, conclusion, steps=5):
    return {"name": name, "conclusion": conclusion, "steps": [{}] * steps}


PUBLISHED = job("publish", "success")
NO_MAC = job("build-macos / macos (release)", "cancelled", steps=0)
RERUN = "run rerun 7 --failed"
WEB = "workflow run pages.yml --ref main"


class FinishMacosReleaseTest(unittest.TestCase):
    def finish(self, *attempts, newest=7, tries=5):
        with tempfile.TemporaryDirectory() as tmp:
            gh = Path(tmp) / "gh"
            gh.write_text(FAKE_GH)
            gh.chmod(gh.stat().st_mode | stat.S_IXUSR)
            state = Path(tmp) / "state.json"
            state.write_text(json.dumps({"attempts": attempts, "newest": newest, "did": []}))
            env = {**os.environ, "PATH": f"{tmp}:{os.environ['PATH']}", "GH_REPO": "o/r",
                   "PAUSE_SECONDS": "0", "TRIES": str(tries)}
            # As macos-retry.yml runs it: not through bash, which hid that the
            # script could not be executed.
            code = subprocess.run([str(SCRIPT), "7"], env=env, capture_output=True).returncode
            return code, json.loads(state.read_text())["did"]

    def test_retries_until_a_mac_takes_the_job(self):
        done = [PUBLISHED, job("build-macos / macos (release)", "success")]
        self.assertEqual(self.finish([PUBLISHED, NO_MAC], [PUBLISHED, NO_MAC], done), (0, [WEB, RERUN, RERUN]))

    def test_gives_up_after_its_tries(self):
        self.assertEqual(self.finish([PUBLISHED, NO_MAC], tries=2), (1, [WEB, RERUN, RERUN]))

    def test_does_not_retry_a_mac_job_that_ran_and_failed(self):
        for conclusion in ("failure", "timed_out", "cancelled"):
            broken = job("stability-macos / Stability (macos)", conclusion)
            self.assertEqual(self.finish([PUBLISHED, NO_MAC, broken]), (1, [WEB]))

    def test_does_not_deploy_or_retry_an_unpublished_release(self):
        self.assertEqual(self.finish([job("test", "failure"), job("publish", "skipped", 0), NO_MAC]), (1, []))

    def test_leaves_a_release_a_newer_push_replaced(self):
        self.assertEqual(self.finish([PUBLISHED, NO_MAC], newest=8), (0, []))


if __name__ == "__main__":
    unittest.main()
