"""Bounded Windows guest progress monitor. No successful test without terminal report."""
import argparse
import json
from pathlib import Path
import subprocess
import time
import unittest

LIMITS = {"BOOT": 20*60, "INSTALLING_CU_ON_26H2": 25*60,
          "RESTART_AFTER_CU": 15*60, "WAIT_FIRST_LOGON_COMPLETE": 12*60,
          "INSTALLING": 8*60}
DEFAULT_LIMIT = 12*60

def read_report(path):
    try:
        value = json.loads(path.read_text(encoding="utf-8-sig"))
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError):
        return {}

def progress(upgrade, report, boot):
    if report.get("Terminal") is True:
        return ("TERMINAL",)
    if report.get("Stage"):
        return ("GUEST", report["Stage"])
    if upgrade.get("Stage"):
        # A reboot observation counts only if it identifies real progress,
        # not merely another timestamp from an unchanged guest.
        return ("UPGRADE", upgrade["Stage"], upgrade.get("Boot"),
                upgrade.get("OS", {}).get("UBR"),
                boot.get("Boot"), boot.get("UBR"))
    return ("BOOT",)

class Deadline:
    def __init__(self, now, total=55*60):
        self.started = self.changed = now
        self.last = ("BOOT",)
        self.total = total

    def check(self, key, now):
        if key == ("TERMINAL",):
            return "DONE"
        if key != self.last:
            self.last, self.changed = key, now
        stage = key[1] if len(key) > 1 else key[0]
        if now-self.started >= self.total:
            return "GUEST_TOTAL_DEADLINE"
        if now-self.changed >= LIMITS.get(stage, DEFAULT_LIMIT):
            return "GUEST_STALLED_" + stage
        return None

def monitor(root, container):
    deadline = Deadline(time.monotonic())
    previous = None
    while True:
        upgrade = read_report(root/"issue2365-upgrade.json")
        report = read_report(root/"issue2365-report.json")
        boot = read_report(root/"issue2365-boot-observation.json")
        key = progress(upgrade, report, boot)
        now = time.monotonic()
        result = deadline.check(key, now)
        if key != previous:
            print("GUEST_PROGRESS", key, flush=True)
            previous = key
        if result == "DONE":
            print("GUEST_TERMINAL_REPORT", report.get("Stage"), flush=True)
            return 0
        if result:
            print(result, "elapsed", round(now-deadline.started), "stage_age",
                  round(now-deadline.changed), flush=True)
            return 4
        try:
            p = subprocess.run(["sudo","docker","inspect","-f","{{.State.Running}}",container],
                               capture_output=True,text=True,timeout=20)
        except subprocess.TimeoutExpired:
            print("VM_INSPECT_TIMEOUT",flush=True)
            return 3
        if p.returncode or p.stdout.strip() != "true":
            print("VM_STOPPED_BEFORE_TERMINAL_REPORT",flush=True)
            return 3
        time.sleep(10)

class MonitorTests(unittest.TestCase):
    def test_stalled_reboot(self):
        d=Deadline(0)
        key=("UPGRADE","RESTART_AFTER_CU","boot",9457,None,None)
        self.assertIsNone(d.check(key,300))
        self.assertIsNone(d.check(key,1199))
        self.assertEqual(d.check(key,1200),"GUEST_STALLED_RESTART_AFTER_CU")
    def test_progress_resets_stage(self):
        d=Deadline(0)
        self.assertIsNone(d.check(("UPGRADE","INSTALLING_CU_ON_26H2"),500))
        self.assertIsNone(d.check(("UPGRADE","RESTART_AFTER_CU"),1800))
        self.assertIsNone(d.check(("GUEST","INSTALLING"),2400))
        self.assertEqual(d.check(("TERMINAL",),2401),"DONE")
    def test_total_deadline(self):
        d=Deadline(0,total=100)
        self.assertEqual(d.check(("GUEST","INSTALLING"),100),"GUEST_TOTAL_DEADLINE")
    def test_heartbeat_not_progress(self):
        self.assertEqual(progress({"Stage":"RESTART_AFTER_CU","Updated":"a"},{},{}),
                         progress({"Stage":"RESTART_AFTER_CU","Updated":"b"},{},{}))
    def test_failure_is_terminal_not_success(self):
        self.assertEqual(progress({},{"Terminal":True,"Stage":"PROBE_FAILED"},{}),("TERMINAL",))
    def test_missing_and_partial_reports(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)/"report.json"
            self.assertEqual(read_report(p),{})
            p.write_text("{")
            self.assertEqual(read_report(p),{})
            p.write_text('{"Terminal":true}')
            self.assertEqual(read_report(p),{"Terminal":True})

if __name__ == "__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("--self-test",action="store_true")
    parser.add_argument("--root",type=Path)
    parser.add_argument("--container")
    args=parser.parse_args()
    if args.self_test:
        unittest.main(argv=[__file__])
    if not args.root or not args.container:
        parser.error("--root and --container required")
    raise SystemExit(monitor(args.root,args.container))
