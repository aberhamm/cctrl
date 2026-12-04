import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
COLLECTOR = ROOT / "lib" / "cctrl_fleet_collect.py"


def task_document():
    return {
        "schema_version": 2,
        "host_id": "local-id",
        "capabilities": {},
        "source_status": {},
        "source_errors": [],
        "rows": [],
    }


def chm_document(version=1):
    return {
        "version": version,
        "generated_at": "2026-12-04T12:00:00+00:00",
        "sessions": [
            {
                "task_key": "claude:session-1",
                "provider": "claude",
                "host_id": "native-host",
                "origin": "external-cli",
                "execution_runtime": "windows-native",
                "control_owner": "external",
                "lifecycle_state": "live",
                "provider_task_id": "session-1",
                "cwd": "C:\\work\\project",
                "name": "project-session",
                "title": "Project session",
                "status": "waiting",
                "status_source": "agents-json",
                "confidence": "high",
                "started_at": "2026-12-04T11:00:00+00:00",
                "action_capabilities": {
                    name: {"available": False, "reason": "discovery-only"}
                    for name in ("tmux_attach", "app_open", "handoff", "cctrl_restore")
                },
            },
            {
                "task_key": "omp:session-2",
                "provider": "omp",
                "host_id": "native-host",
                "origin": "external-cli",
                "execution_runtime": "windows-native",
                "control_owner": "external",
                "lifecycle_state": "live",
                "provider_task_id": "session-2",
                "cwd": "C:\\work\\other",
                "status": "unknown",
                "status_source": "lease",
                "confidence": "medium",
                "action_capabilities": {},
            },
        ],
        "warnings": [{"provider": "omp", "message": "synthetic warning"}],
    }


class ChmFleetCollectorTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.local = self.root / "local.json"
        self.local.write_text(json.dumps(task_document()), encoding="utf-8")

    def tearDown(self):
        self.tmp.cleanup()

    def script(self, name, body):
        path = self.root / f"{name}.py"
        path.write_text(body, encoding="utf-8")
        return path

    def executable(self, name, body):
        """Write a fake command the collector can exec directly, like a real chm binary."""
        script = self.script(name, body)
        if os.name == "nt":
            wrapper = script.with_suffix(".cmd")
            wrapper.write_text(f'@"{sys.executable}" "{script}" %*\r\n', encoding="utf-8")
            return wrapper
        script.write_text(f"#!{sys.executable}\n{body}", encoding="utf-8")
        script.chmod(0o755)
        return script

    def collect(self, hosts, *, ssh=None, timeout=1):
        hosts_file = self.root / "hosts.json"
        output = self.root / "results"
        command = [sys.executable, str(COLLECTOR), "collect", "--hosts-file", str(hosts_file),
                   "--output-dir", str(output), "--timeout", str(timeout)]
        if ssh:
            command.extend(["--ssh-bin", f"{sys.executable} {ssh}"])
        hosts_file.write_text(json.dumps(hosts), encoding="utf-8")
        run = subprocess.run(command, text=True, capture_output=True, check=True)
        paths = [Path(line) for line in run.stdout.splitlines() if line]
        return [json.loads(path.read_text(encoding="utf-8")) for path in paths], paths

    def merge(self, paths):
        run = subprocess.run(
            [sys.executable, str(COLLECTOR), "merge", "--local-file", str(self.local)],
            input="".join(f"{path}\n" for path in paths), text=True, capture_output=True, check=True,
        )
        return json.loads(run.stdout)

    def test_local_success_maps_rows_warnings_and_capabilities(self):
        payload = self.root / "payload.json"
        payload.write_text(json.dumps(chm_document()), encoding="utf-8")
        chm = self.executable("fake-chm", "import pathlib,sys\nsys.stdout.write(pathlib.Path(sys.argv[1]).read_text())\n")
        results, paths = self.collect({
            "native": {"hostname": "localhost", "chm": {"local": True, "command": f"{chm} {payload}"}}
        })
        self.assertEqual(results[0]["status"], "ok")
        self.assertEqual(results[0]["capabilities"]["warnings"], chm_document()["warnings"])
        fleet = self.merge(paths)
        self.assertEqual(fleet["status"], "ok")
        rows = [row for row in fleet["rows"] if row.get("host") == "native"]
        self.assertEqual({row["provider"] for row in rows}, {"claude", "omp"})
        self.assertEqual(rows[0]["action_hint"], "none")
        for row in rows:
            self.assertEqual(row["status_source"], "agents-json" if row["provider"] == "claude" else "lease")
            self.assertIn(row["confidence"], {"high", "medium"})
            self.assertTrue(all(action == {"supported": False, "reason": "chm-discovery-only-no-tmux-control"}
                                for action in row["action_capabilities"].values()))

    def test_remote_success_uses_fake_ssh(self):
        payload = self.root / "remote.json"
        payload.write_text(json.dumps(chm_document()), encoding="utf-8")
        ssh = self.script("fake-ssh", f"import pathlib,sys\npathlib.Path({str(payload)!r}).open()\nsys.stdout.write(pathlib.Path({str(payload)!r}).read_text())\n")
        results, _ = self.collect({
            "windows": {"hostname": "windows.invalid", "user": "operator", "chm": {"command": "C:\\Tools\\chm.exe sessions --json"}}
        }, ssh=ssh)
        self.assertEqual(results[0]["status"], "ok")
        self.assertEqual(len(results[0]["rows"]), 2)

    def test_unreachable_and_timeout_are_partial_after_merge(self):
        failed = self.executable("failed-chm", "import sys\nsys.exit(9)\n")
        slow = self.executable("slow-chm", "import time\ntime.sleep(2)\n")
        for alias, command, timeout, expected in (
            ("failed", failed, 1, "unavailable"), ("slow", slow, 0.05, "timeout")
        ):
            with self.subTest(alias=alias):
                results, paths = self.collect({alias: {"hostname": "localhost", "chm": {"local": True, "command": str(command)}}}, timeout=timeout)
                self.assertEqual(results[0]["status"], expected)
                fleet = self.merge(paths)
                self.assertEqual(fleet["status"], "partial")
                self.assertEqual(fleet["rows"][0]["remote_status"], expected)

    def test_invalid_json_and_unknown_version_are_partial(self):
        invalid = self.executable("invalid-chm", "print('{invalid')\n")
        version_file = self.root / "version.json"
        version_file.write_text(json.dumps(chm_document(version=2)), encoding="utf-8")
        unknown = self.executable("unknown-chm", f"print(open({str(version_file)!r}, encoding='utf-8').read())\n")
        for alias, command, code in (
            ("invalid", invalid, "chm-malformed-json"), ("unknown", unknown, "invalid-chm-version")
        ):
            with self.subTest(alias=alias):
                results, paths = self.collect({alias: {"hostname": "localhost", "chm": {"local": True, "command": str(command)}}})
                self.assertEqual(results[0]["status"], "malformed")
                self.assertEqual(results[0]["error"]["code"], code)
                self.assertEqual(self.merge(paths)["status"], "partial")


if __name__ == "__main__":
    unittest.main()
