"""Usage: python3 windows/tests/model_limits.py <AIUsageStatus executable or DLL>."""
import base64
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


if len(sys.argv) < 2:
    raise SystemExit(__doc__)
binary = Path(sys.argv.pop(1)).resolve()
command = [shutil.which("dotnet") or "dotnet", str(binary)] if binary.suffix == ".dll" else [str(binary)]
hour = 3_600_000
week = 168 * hour
start = 1_794_960_000_000
owner = "user|org"


def iso(ms):
    return dt.datetime.fromtimestamp(ms / 1000, dt.timezone.utc).isoformat()


def limit(used, reset=None):
    return {"used_percentage": used, "resets_at": reset / 1000 if reset else 0}


# Antigravity CLI 를 흉내 낸다: 받은 인자를 남기고, --log-file 에 로그인 기록을 쓰고, FAKE_AGY_OUTPUT 의 /quota 결과를 낸다
FAKE_AGY = """#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
with open(os.environ["FAKE_AGY_CALLS"], "a", encoding="utf-8") as f:
    f.write(" ".join(args[:2]) + "\\n")
log = args[args.index("--log-file") + 1]
with open(log, "w", encoding="utf-8") as f:
    f.write("I1202 auth.go:42] applyAuthResult: email=Tester@Example.com, authMethod=consumer\\n")
sys.stdout.write(open(os.environ["FAKE_AGY_OUTPUT"], encoding="utf-8").read())
"""


def zulu(ms):
    return dt.datetime.fromtimestamp(ms / 1000, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def bucket(id, window, remaining, reset=None):
    return {"id": id, "name": id, "window": window, "remaining_fraction": remaining,
            "reset_time": zulu(reset) if reset else "1970-01-01T00:00:00Z"}


def quota(gemini, other, turns=0):
    return {"conversation_id": "", "status": "SUCCESS", "response": "", "num_turns": turns,
            "usage": {"input_tokens": 0, "output_tokens": 0, "total_tokens": 0},
            "command": {"name": "usage", "data": {"groups": [
                {"name": "Gemini Models", "buckets": gemini},
                {"name": "Claude and GPT models", "buckets": other}]}}}


def gemini_window(id, minutes, used, reset=None, name=None):
    w = {"id": id, "minutes": minutes, "used_percentage": used, "resets_at": reset / 1000 if reset else 0}
    if name:
        w["name"] = name
    return w


class ModelLimits(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.cache = self.home / ".cache" / "ai-usage"
        (self.cache / "claude").mkdir(parents=True)
        (self.home / ".claude.json").write_text(json.dumps(
            {"oauthAccount": {"accountUuid": "user", "organizationUuid": "org"}}))

    def cache_file(self, content, at=start, name="usage-command.json"):
        path = self.cache / "claude" / name
        path.write_text(json.dumps(content))
        os.utime(path, ns=(at * 1_000_000, at * 1_000_000))
        return path

    def environment(self, extra=None):
        return {**os.environ, "AIUSAGE_HOME": str(self.home), "AIUSAGE_LANG": "ko", **(extra or {})}

    def cli(self, *args, now=start, env=None):
        result = subprocess.check_output([*command, *args, "--now", iso(now)],
            env=self.environment(env), encoding="utf-8")
        return json.loads(result)

    def alerts(self, models=True, enabled=True, now=start, env=None):
        return self.cli("--alerts-once", "--limit-alerts", str(int(enabled)),
                        "--model-alerts", str(int(models)), now=now, env=env)

    def history(self):
        return [json.loads(line) for line in (self.cache / "history.jsonl").read_text().splitlines()]

    def test_enable_restart_history_and_trend(self):
        self.cache_file({"account": owner, "seven_day": limit(20, start + week),
                         "models": {"Fable": limit(95, start + week)}})
        self.assertEqual(self.cli("--alerts-once"), [])
        self.assertFalse((self.cache / "history.jsonl").exists())
        events = self.alerts()
        self.assertEqual([e["title"] for e in events], ["Claude Fable 한도 5% 남음"])
        self.assertEqual(self.alerts(), [])
        states = json.loads((self.cache / "alerts.json").read_text())["windows"]
        self.assertEqual(len(states), 2)
        self.assertEqual(next(v["low"] for k, v in states.items() if k.endswith("/model/RmFibGU")), "sent")
        # SourceScan first, then persisted live history plus a second scan.
        self.assertEqual(self.cli("--trend-json")["claude"]["week"]["used"], 20)
        self.assertEqual(self.cli("--record-once"), 1)
        self.assertEqual(self.cli("--record-once"), 0)
        self.assertEqual([(r["source"], r["used"]) for r in self.history()], [("claude-usage", 20)])
        self.assertEqual(self.cli("--trend-json")["claude"]["week"]["used"], 20)

    def test_cancellation_and_deterministic_order(self):
        reset = start + 3 * hour
        self.cache_file({"account": owner, "five_hour": limit(91, reset), "seven_day": limit(92, reset),
                         "models": {"Z/2": limit(96, reset), "Fable": limit(95, reset)}})
        events = self.alerts()
        self.assertEqual([(e["minutes"], e["model"]) for e in events],
                         [(300, None), (10080, None), (10080, "Fable"), (10080, "Z/2")])
        self.assertEqual(self.alerts(models=False), [])
        self.assertEqual(self.alerts(), [])
        states = json.loads((self.cache / "alerts.json").read_text())["windows"]
        self.assertTrue(all(v["pending"] == ("/model/" not in k) for k, v in states.items()))
        self.assertEqual([(e["kind"], e["model"]) for e in self.alerts(now=reset)],
                         [("reset", None), ("reset", None)])

    def test_hidden_or_missing_model_reset(self):
        reset = start + 3 * hour
        content = {"account": owner, "models": {"Fable": limit(95, reset)}}
        path = self.cache_file(content)
        self.assertEqual(len(self.alerts()), 1)
        self.assertEqual(self.cli("--record-once"), 0)
        self.assertEqual(self.history(), [])
        self.assertIsNone(self.cli("--trend-json")["claude"]["week"])
        self.assertEqual(self.alerts(now=start + hour + 1), [])
        path.unlink()
        self.assertEqual(self.alerts(now=start + 2 * hour), [])
        self.cache_file(content, start + 2 * hour)
        self.assertEqual(self.alerts(now=start + 2 * hour), [])
        path.unlink()
        self.assertEqual([e["title"] for e in self.alerts(now=reset + hour)],
                         ["Claude Fable 한도가 초기화됐습니다"])
        self.assertEqual(self.alerts(now=reset + hour), [])

    def test_early_reset_trusts_fresh_usage(self):
        # 한도가 예정보다 일찍 초기화됐지만 서버가 주는 초기화 시각은 그대로다. 초기화 전 값(99%)과
        # 대화 없이 열린 세션이 방금 다시 쓴 옛 값(98%)보다, 10분 안에 /usage 로 받은 값(2%)을 쓴다.
        reset = start + 2 * 24 * hour
        self.cache_file({"account": owner, "seven_day": limit(99, reset)}, at=start - hour, name="before.json")
        self.cache_file({"account": owner, "seven_day": limit(2, reset - 60_000)}, at=start - 60_000)
        self.cache_file({"account": owner, "seven_day": limit(98, reset)}, at=start - 10_000, name="stale.json")
        self.assertEqual(self.alerts(models=False), [])
        self.assertEqual(self.cli("--record-once"), 1)
        self.assertEqual([(r["source"], r["used"]) for r in self.history()], [("claude-usage", 2)])
        trend = self.cli("--trend-json")["claude"]
        self.assertEqual(trend["week"]["used"], 2)
        self.assertEqual([p["used"] for p in trend["week"]["points"]], [2])
        self.assertTrue(any(d["reset"] for d in trend["days"]))

    def test_old_usage_keeps_highest_session_value(self):
        # /usage 값이 10분보다 오래됐으면 지금 규칙 그대로: 같은 창에서 가장 높은 세션 값
        reset = start + 2 * 24 * hour
        self.cache_file({"account": owner, "seven_day": limit(2, reset)}, at=start - 20 * 60_000)
        self.cache_file({"account": owner, "seven_day": limit(98, reset)}, at=start - 10_000, name="session.json")
        self.assertEqual([e["minutes"] for e in self.alerts(models=False)], [10080])

    def test_late_reset(self):
        self.cache_file({"account": owner, "models": {"Fable": limit(95, start + hour)}})
        self.assertEqual(len(self.alerts()), 1)
        self.assertEqual(self.alerts(now=start + 2 * hour + 1), [])
        states = json.loads((self.cache / "alerts.json").read_text())["windows"]
        self.assertEqual(next(iter(states.values()))["reset"], "skipped")

    def test_parent_off_cancels_all_pending(self):
        self.cache_file({"account": owner, "seven_day": limit(92, start + hour),
                         "models": {"Fable": limit(95, start + hour)}})
        self.assertEqual(len(self.alerts()), 2)
        self.assertEqual(self.alerts(enabled=False), [])
        self.assertEqual(self.alerts(), [])
        self.assertEqual(self.alerts(now=start + hour), [])
        states = json.loads((self.cache / "alerts.json").read_text())["windows"]
        self.assertTrue(all(not w["pending"] and w["reset"] == "cancelled" for w in states.values()))

    def test_command_reset_range_and_unknown_rearm(self):
        too_far = start + week + 1
        self.cache_file({"account": owner, "seven_day": limit(93, too_far),
                         "models": {"Fable": limit(95, too_far), "Exact": limit(95, too_far - 1)}})
        notices = self.alerts()
        self.assertEqual([(e["model"], e["body"] is None) for e in notices],
                         [(None, True), ("Exact", False), ("Fable", True)])
        self.assertTrue(self.cli("--trend-json")["claude"]["days"][-1]["rough"])
        self.assertEqual(self.cli("--record-once"), 1)
        row, = self.history()
        self.assertEqual((row["resetMs"], row["quality"]), (None, "rough"))
        content = {"account": owner, "models": {"Fable": limit(95)}}
        self.cache_file(content, start + week - 1)
        self.assertEqual(self.alerts(now=start + week - 1), [])
        self.cache_file(content, start + week)
        self.assertEqual([(e["kind"], e["model"]) for e in self.alerts(now=start + week)],
                         [("reset", "Exact"), ("low", "Fable")])

    def test_account_filename_and_future_observation(self):
        content = {"seven_day": limit(95, start + week), "models": {"Fable": limit(95)}}
        for tag in ({}, {"account": "other|org"}, {"account": owner}):
            self.cache_file({**content, **tag}, start + 1 if tag.get("account") == owner else start)
            self.assertEqual(self.alerts(), [])
            self.assertEqual(self.cli("--record-once"), 0)
            self.assertIsNone(self.cli("--trend-json")["claude"]["week"])
        (self.home / ".claude.json").unlink()
        self.assertEqual(self.alerts(now=start + 1), [])

    def test_session_ignores_models_and_keeps_long_reset(self):
        reset = start + week + 1
        self.cache_file({"source": "usage", "account": owner, "seven_day": limit(94, reset),
                         "models": {"Fable": limit(99)}}, name="session.json")
        self.assertEqual([(e["scope"], e["body"] is None) for e in self.alerts()], [("overall", False)])
        self.assertEqual(self.cli("--record-once"), 1)
        row, = self.history()
        self.assertEqual((row["source"], row["resetMs"], row["quality"]), ("claude-session", reset, "observed"))

    def test_model_learns_reset_after_display_expires(self):
        self.cache_file({"account": owner, "models": {"Fable": limit(95, start + week + 1)}})
        event, = self.alerts(now=start + hour + 1)
        self.assertIsNone(event["body"])
        reset = start + 3 * hour
        self.cache_file({"account": owner, "models": {"Fable": limit(95, reset)}}, start + 2 * hour)
        self.assertEqual(self.alerts(now=start + 2 * hour), [])
        self.assertEqual([(e["kind"], e["model"]) for e in self.alerts(now=reset)], [("reset", "Fable")])

    def test_delayed_model_cannot_restore_an_older_generation(self):
        self.cache_file({"account": owner, "models": {"Fable": limit(95, start + week)}})
        self.assertEqual(len(self.alerts()), 1)
        before = (self.cache / "alerts.json").read_bytes()
        self.cache_file({"account": owner, "models": {"Fable": limit(98, start + hour)}}, start - hour)
        self.assertEqual(self.alerts(), [])
        self.assertEqual((self.cache / "alerts.json").read_bytes(), before)

    def test_desktop_and_codex_rollout(self):
        desktop = self.home / "AppData/Local/Claude-Data/claude_test"
        desktop.mkdir(parents=True)
        (desktop / "plan-usage-history.json").write_text(json.dumps({"samples": [
            {"org": "org", "t": start, "u": {"sd": 95}}, {"org": "other", "t": start, "u": {"sd": 100}}]}))
        codex = self.home / ".codex"
        sessions = codex / "sessions" / dt.datetime.fromtimestamp(start / 1000).strftime("%Y/%m/%d")
        sessions.mkdir(parents=True)
        (codex / "auth.json").write_text('{"tokens":{"account_id":"test"}}')
        header = {"type": "session_meta", "payload": {"creator_account_id": "test"}}
        rollout = sessions / "rollout-test.jsonl"
        def write(slot, at):
            line = {"timestamp": iso(at), "payload": {"rate_limits": {slot: {
                "used_percent": 96, "window_minutes": 10080, "resets_at": (start + week) // 1000}}}}
            rollout.write_text(json.dumps(header) + "\n" + json.dumps(line) + "\n")
        write("primary", start)
        self.assertEqual([e["provider"] for e in self.alerts()], ["claude", "codex"])
        write("secondary", start + 1)
        self.assertEqual(self.alerts(now=start + 1), [])
        self.assertEqual(self.cli("--record-once", now=start + 1), 2)
        self.assertEqual({r["source"] for r in self.history()}, {"claude-desktop", "codex-rollout"})

    def test_storage_failure(self):
        self.cache_file({"account": owner, "models": {"Fable": limit(95)}})
        target = self.cache / "alerts.json"
        target.mkdir()
        with self.assertRaises(subprocess.CalledProcessError) as failure:
            self.alerts()
        self.assertEqual(failure.exception.stdout, "")
        target.rmdir()
        self.assertEqual(len(self.alerts()), 1)

    @unittest.skipIf(os.name == "nt" or getattr(os, "geteuid", lambda: 0)() == 0, "requires POSIX permission checks")
    def test_failed_state_write_emits_nothing_and_retries(self):
        self.cache_file({"account": owner, "models": {"Fable": limit(95)}})
        self.cache.chmod(0o555)
        try:
            with self.assertRaises(subprocess.CalledProcessError) as failure:
                self.alerts()
            self.assertEqual(failure.exception.stdout, "")
            self.assertFalse((self.cache / "alerts.json").exists())
        finally:
            self.cache.chmod(0o755)
        self.assertEqual(len(self.alerts()), 1)
        self.assertEqual(self.alerts(), [])

    @unittest.skipIf(os.name == "nt", "creating symlinks may require elevated privileges")
    def test_link_escape_rejected_before_read(self):
        (self.cache / "alerts.json").symlink_to(self.home.parent / "outside-test-alerts.json")
        with self.assertRaises(subprocess.CalledProcessError):
            self.alerts()
        self.assertFalse((self.cache / "accounts.json").exists())

    # MARK: Gemini(Antigravity /quota)

    def gemini_env(self, login=True):
        agy = self.home / "bin" / "agy"
        if not agy.exists():
            agy.parent.mkdir()
            agy.write_text(FAKE_AGY, encoding="utf-8")
            agy.chmod(0o755)
        return {"AIUSAGE_AGY": str(agy), "AIUSAGE_GEMINI_LOGIN": "1" if login else "0",
                "FAKE_AGY_OUTPUT": str(self.home / "agy-output.json"), "FAKE_AGY_CALLS": str(self.home / "agy-calls"),
                "AIUSAGE_CLAUDE_USAGE": "0", "PATH": "/usr/bin:/bin"}

    def gemini_file(self, windows, at=start, account="a" * 64):
        (self.cache / "gemini.json").write_text(json.dumps({"account": account, "at": at / 1000, "windows": windows}))

    def test_gemini_alerts_history_and_trend(self):
        env = self.gemini_env()
        self.gemini_file([
            gemini_window("gemini-weekly", 10080, 20, start + week),
            gemini_window("gemini-5h", 300, 92, start + 3 * hour),
            gemini_window("3p-weekly", 10080, 0, name="Claude·GPT"),
            gemini_window("3p-5h", 300, 96, start + 3 * hour, name="Claude·GPT")])
        self.assertEqual([(e["provider"], e["minutes"], e["model"], e["title"]) for e in self.alerts(models=False, env=env)],
                         [("gemini", 300, None, "Gemini 5시간 한도 8% 남음")])
        self.assertEqual([(e["minutes"], e["model"], e["title"]) for e in self.alerts(env=env)],
                         [(300, "Claude·GPT", "Gemini Claude·GPT 5시간 한도 4% 남음")])
        self.assertEqual(self.alerts(env=env), [])
        states = json.loads((self.cache / "alerts.json").read_text())["windows"]
        model = base64.urlsafe_b64encode("Claude·GPT".encode()).decode().rstrip("=")
        self.assertEqual(sorted(k.split("/", 2)[2] for k in states), sorted(["300", "300/model/" + model, "10080", "10080/model/" + model]))
        self.assertTrue(all(k.startswith("gemini/") for k in states))
        # 주간 기본 줄만 기록·추이에 남는다(모델별 줄과 5시간은 남기지 않는다)
        self.assertEqual(self.cli("--record-once", env=env), 1)
        self.assertEqual([(r["provider"], r["minutes"], r["source"], r["used"]) for r in self.history()],
                         [("gemini", 10080, "gemini-quota", 20)])
        self.assertEqual(self.cli("--trend-json", env=env)["gemini"]["week"]["used"], 20)
        self.assertEqual([(e["kind"], e["model"]) for e in self.alerts(now=start + 3 * hour, env=env)],
                         [("reset", None), ("reset", "Claude·GPT")])
        # 로그아웃하면 Gemini 값을 쓰지 않는다
        logged_out = self.gemini_env(login=False)
        self.assertIsNone(self.cli("--trend-json", env=logged_out)["gemini"]["week"])
        self.assertEqual(self.cli("--record-once", env=logged_out), 0)

    def test_gemini_other_account_and_model_alert_cancel(self):
        env = self.gemini_env()
        self.gemini_file([gemini_window("3p-5h", 300, 95, start + hour, name="Claude·GPT")])
        self.assertEqual(len(self.alerts(env=env)), 1)
        self.assertEqual(self.alerts(models=False, env=env), [])
        states = json.loads((self.cache / "alerts.json").read_text())["windows"]
        self.assertTrue(all(not w["pending"] and w["reset"] == "cancelled" for w in states.values()))
        self.gemini_file([gemini_window("gemini-5h", 300, 95, start + hour)], account=None)
        self.assertEqual(self.alerts(env=env), [])
        self.assertEqual(self.cli("--record-once", env=env), 0)

    @unittest.skipIf(os.name == "nt", "the fake agy is a POSIX script")
    def test_gemini_fetch_parse_and_stop(self):
        env = self.gemini_env()
        output = self.home / "agy-output.json"
        calls = self.home / "agy-calls"
        now = int(dt.datetime.now(dt.timezone.utc).timestamp() * 1000)
        output.write_text(json.dumps(quota(
            [bucket("gemini-weekly", "weekly", 0.9, now + 5 * 24 * hour), bucket("gemini-5h", "5h", 0.25, now + 2 * hour)],
            [bucket("3p-weekly", "weekly", 1.0), bucket("3p-5h", "5h", 1.0)])) + "\n")
        def print_once(extra=None):
            return subprocess.check_output([*command, "--print"], env=self.environment({**env, **(extra or {})}),
                                           encoding="utf-8", timeout=120)
        text = print_once()
        self.assertIn("Claude·GPT 5시간: 사용 0", text)
        self.assertEqual(calls.read_text().splitlines(), ["-p /quota"])
        saved = json.loads((self.cache / "gemini.json").read_text())
        self.assertEqual(saved["account"], hashlib.sha256(b"tester@example.com").hexdigest())
        self.assertEqual([(w["id"], w["minutes"], w["used_percentage"], w.get("name")) for w in saved["windows"]],
                         [("gemini-weekly", 10080, 10, None), ("gemini-5h", 300, 75, None),
                          ("3p-weekly", 10080, 0, "Claude·GPT"), ("3p-5h", 300, 0, "Claude·GPT")])
        self.assertEqual(saved["windows"][1]["resets_at"], (now + 2 * hour) // 1000)
        self.assertEqual(saved["windows"][2]["resets_at"], 0)
        self.assertFalse((self.cache / "gemini-agy.log").exists())
        # 로그인 전이면 agy 를 띄우지 않는다
        self.assertIn("Antigravity 로그인이 필요합니다", print_once({"AIUSAGE_GEMINI_LOGIN": "0"}))
        self.assertEqual(len(calls.read_text().splitlines()), 1)
        # /quota 가 모델을 불렀으면 값을 쓰지 않고 다시는 묻지 않는다
        output.write_text(json.dumps(quota([bucket("gemini-5h", "5h", 0.1, now + hour)], [], turns=1)))
        self.assertIn("/quota 가 모델을 불렀습니다", print_once())
        self.assertTrue((self.cache / "gemini-quota-disabled").exists())
        self.assertEqual(json.loads((self.cache / "gemini.json").read_text()), saved)
        self.assertIn("꺼짐", print_once())
        self.assertEqual(len(calls.read_text().splitlines()), 2)


if __name__ == "__main__":
    unittest.main()
