"""Tests of the check step of the Home Assistant restore test."""

import asyncio
import base64
import contextlib
from datetime import UTC, datetime, timedelta
import hashlib
import hmac
import io
import json
from pathlib import Path
import sys
import unittest

APP = Path(__file__).parents[3] / "kubernetes/apps/home-assistant-restore/restore-test/app"
sys.path.insert(0, str(APP / "resources"))

import check  # noqa: E402

NOW = datetime(2026, 12, 27, 12, 0, tzinfo=UTC)


def user(name: str, admin: bool = True, **changes) -> dict:
    return {
        "id": name,
        "group_ids": ["system-admin" if admin else "system-users"],
        "is_owner": False,
        "is_active": True,
        "system_generated": False,
        **changes,
    }


def refresh_token(name: str, expire_at: float | None = None) -> dict:
    return {"id": f"token-{name}", "user_id": name, "jwt_key": f"key-{name}", "expire_at": expire_at}


def decode(part: str) -> dict:
    return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))


class AgeTest(unittest.TestCase):
    def test_age_limit_is_48_hours(self):
        check.check_age((NOW - timedelta(hours=47)).isoformat(), NOW)
        with self.assertRaisesRegex(check.CheckFailed, "49 hours"):
            check.check_age((NOW - timedelta(hours=49)).isoformat(), NOW)


class ToleranceTest(unittest.TestCase):
    def test_within_two_percent(self):
        self.assertTrue(check.within(980, 1000, 0.02))
        self.assertTrue(check.within(1020, 1000, 0.02))
        self.assertFalse(check.within(979, 1000, 0.02))


class TokenTest(unittest.TestCase):
    NOW = 1_800_000_000

    def issuer(self, users: list[dict], tokens: list[dict]) -> str:
        token = check.admin_token(
            {"data": {"users": users, "refresh_tokens": tokens}}, self.NOW
        )
        return decode(token.split(".")[1])["iss"]

    def test_admin_token_uses_active_admin(self):
        users = [user("off", is_active=False), user("guest", admin=False), user("admin")]
        tokens = [refresh_token(item["id"]) for item in users]
        token = check.admin_token(
            {"data": {"users": users, "refresh_tokens": tokens}}, self.NOW
        )
        head, body, signature = token.split(".")
        self.assertEqual(decode(head), {"alg": "HS256", "typ": "JWT"})
        self.assertEqual(
            decode(body),
            {"iss": "token-admin", "iat": self.NOW, "exp": self.NOW + 1800},
        )
        expected = hmac.new(b"key-admin", f"{head}.{body}".encode(), hashlib.sha256).digest()
        self.assertEqual(
            base64.urlsafe_b64decode(signature + "=" * (-len(signature) % 4)), expected
        )

    def test_admin_token_does_not_use_system_user(self):
        users = [user("system", system_generated=True), user("admin")]
        self.assertEqual(
            self.issuer(users, [refresh_token("system"), refresh_token("admin")]),
            "token-admin",
        )

    def test_admin_token_does_not_use_expired_token(self):
        # Home Assistant removes an expired token when it starts
        tokens = [
            {**refresh_token("admin", self.NOW - 1), "id": "expired"},
            {**refresh_token("admin", self.NOW + 90000), "id": "valid"},
        ]
        self.assertEqual(self.issuer([user("admin")], tokens), "valid")

    def test_no_admin_fails(self):
        # Not SystemExit, because the other checks must still run
        with self.assertRaisesRegex(check.CheckFailed, "no administrator"):
            self.issuer([user("guest", admin=False)], [refresh_token("guest")])


class ThreadTest(unittest.TestCase):
    DATASETS = {
        "data": {
            "datasets": [
                {"id": "one", "tlv": "0e08000000000001000002083333333344444444"},
                {"id": "two", "tlv": "0e080000000000010000" "02081111111122222222"},
            ],
            "preferred_dataset": "two",
        }
    }

    def test_extended_pan_id_from_preferred_dataset(self):
        self.assertEqual(
            check.extended_pan_id(self.DATASETS), bytes.fromhex("1111111122222222")
        )

    def test_no_preferred_dataset_fails(self):
        data = {"data": {**self.DATASETS["data"], "preferred_dataset": None}}
        with self.assertRaisesRegex(check.CheckFailed, "preferred"):
            check.extended_pan_id(data)


class FakeSocket:
    """The WebSocket API of an instance with two devices."""

    def __init__(self):
        self.sent = []
        self.replies = [{"type": "auth_required"}]

    async def __aenter__(self):
        return self

    async def __aexit__(self, *_):
        return None

    async def send_json(self, message):
        self.sent.append(message)
        if message["type"] == "auth":
            self.replies.append({"type": "auth_ok"})
        else:
            self.replies.append({"id": message["id"], "success": True, "result": [{}, {}]})

    async def receive_json(self):
        return self.replies.pop(0)


class LiveCountTest(unittest.TestCase):
    def test_count_asks_the_running_instance(self):
        # Home Assistant saves the registry files up to three minutes later
        socket = FakeSocket()
        opened = []

        def connect(url, **_):
            opened.append(url)
            return socket

        count = asyncio.run(
            check.registry_count(connect, "https://127.0.0.1:8123", "token", "device")
        )
        self.assertEqual(count, 2)
        self.assertEqual(opened, ["https://127.0.0.1:8123/api/websocket"])
        self.assertEqual(socket.sent[0], {"type": "auth", "access_token": "token"})
        self.assertEqual(socket.sent[1]["type"], "config/device_registry/list")


class MatterNodesTest(unittest.TestCase):
    def wait(self, *answers, timeout=5.0):
        answers = list(answers)

        async def fetch():
            answer = answers.pop(0) if len(answers) > 1 else answers[0]
            if isinstance(answer, Exception):
                raise answer
            return answer

        return asyncio.run(check.wait_for_nodes(fetch, {10, 11}, timeout, pause=0.01))

    def test_waits_for_a_slow_matter_server(self):
        self.assertEqual(self.wait(OSError(), [10], [10, 11, 12]), 3)

    def test_missing_node_fails_after_the_timeout(self):
        with self.assertRaisesRegex(check.CheckFailed, "1 of 2 nodes are missing"):
            self.wait([10], timeout=0.05)

    def test_no_answer_fails_after_the_timeout(self):
        with self.assertRaisesRegex(check.CheckFailed, "no answer: OSError"):
            self.wait(OSError("private"), timeout=0.05)


class RunTest(unittest.TestCase):
    def run_all(self, *checks) -> tuple[int, list[str]]:
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = asyncio.run(check.run_checks(list(checks)))
        return code, out.getvalue().splitlines()

    def test_failed_check_does_not_stop_the_others(self):
        async def bad():
            raise check.CheckFailed("reason")

        async def good():
            return "3 of 3"

        code, lines = self.run_all(("a", bad), ("b", good))
        self.assertEqual(lines, ["FAIL a: reason", "PASS b: 3 of 3"])
        self.assertEqual(code, 1)

    def test_unexpected_error_shows_only_its_type(self):
        async def broken():
            raise ValueError("sensor.bedroom")

        code, lines = self.run_all(("a", broken))
        self.assertEqual((code, lines), (1, ["FAIL a: ValueError"]))

    def test_all_good_is_zero(self):
        async def good():
            return "fine"

        self.assertEqual(self.run_all(("a", good))[0], 0)


if __name__ == "__main__":
    unittest.main()
