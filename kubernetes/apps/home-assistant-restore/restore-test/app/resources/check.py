"""Make sure that the restored Home Assistant holds the data of the backup.

The log goes to the log store, so it has only counts, versions, integration
names and the types of errors. It never has names or states of entities.
"""

import asyncio
import base64
from collections import Counter
from collections.abc import Awaitable, Callable
from datetime import UTC, datetime, timedelta
import hashlib
import hmac
import json
from pathlib import Path
import time

STORAGE = Path("/config/.storage")
START_TIMEOUT = 40 * 60
MATTER_TIMEOUT = 5 * 60
MATTER_URL = "ws://127.0.0.1:5580/ws"
MAX_AGE = timedelta(hours=48)
WINDOW = timedelta(hours=2)
EXTENDED_PAN_ID = 2


class CheckFailed(Exception):
    """A check failed. The message has no private data."""


def check_age(date: str, now: datetime) -> str:
    """The backup must be recent."""
    age = now - datetime.fromisoformat(date)
    hours = round(age.total_seconds() / 3600)
    if age > MAX_AGE:
        raise CheckFailed(f"the backup is {hours} hours old")
    return f"{hours} hours"


def within(actual: int, expected: int, tolerance: float) -> bool:
    """Compare two counts."""
    return abs(actual - expected) <= expected * tolerance


def admin_token(auth: dict, now: int) -> str:
    """Sign an access token for an administrator of the restored instance."""
    admins = {
        user["id"]
        for user in auth["data"]["users"]
        if user["is_active"]
        and not user["system_generated"]
        and (user["is_owner"] or "system-admin" in user["group_ids"])
    }
    # Home Assistant removes an expired refresh token when it starts
    tokens = [
        token
        for token in auth["data"]["refresh_tokens"]
        if token["user_id"] in admins
        and (token.get("expire_at") is None or token["expire_at"] > now + 3600)
    ]
    if not tokens:
        raise CheckFailed("no administrator with a refresh token")
    token = tokens[0]

    def encode(data: bytes) -> str:
        return base64.urlsafe_b64encode(data).rstrip(b"=").decode()

    head = encode(json.dumps({"alg": "HS256", "typ": "JWT"}).encode())
    body = encode(json.dumps({"iss": token["id"], "iat": now, "exp": now + 1800}).encode())
    signature = hmac.new(token["jwt_key"].encode(), f"{head}.{body}".encode(), hashlib.sha256)
    return f"{head}.{body}.{encode(signature.digest())}"


def extended_pan_id(datasets: dict) -> bytes:
    """Return the ID of the preferred Thread network of Home Assistant."""
    preferred = datasets["data"].get("preferred_dataset")
    for dataset in datasets["data"]["datasets"]:
        if dataset["id"] == preferred:
            data = bytes.fromhex(dataset["tlv"])
            while data:
                kind, length = data[0], data[1]
                if kind == EXTENDED_PAN_ID:
                    return data[2 : 2 + length]
                data = data[2 + length :]
    raise CheckFailed("Home Assistant has no preferred Thread network")


async def run_checks(checks: list[tuple[str, Callable[[], Awaitable[str]]]]) -> int:
    """Run every check, also after a failure. Return the exit code."""
    code = 0
    for name, function in checks:
        try:
            print(f"PASS {name}: {await function()}", flush=True)
        except CheckFailed as err:
            print(f"FAIL {name}: {err}", flush=True)
            code = 1
        except Exception as err:  # the message can hold private data
            print(f"FAIL {name}: {type(err).__name__}", flush=True)
            code = 1
    return code


async def registry_count(connect, base: str, token: str, kind: str) -> int:
    """Ask the running instance for the size of the device or entity registry.

    The files are not enough: Home Assistant saves them up to three minutes
    after a change, so at first they are the files of the backup.
    """
    async with connect(f"{base}/api/websocket", max_msg_size=0) as socket:
        await socket.receive_json()
        await socket.send_json({"type": "auth", "access_token": token})
        if (await socket.receive_json())["type"] != "auth_ok":
            raise CheckFailed("the login failed")
        await socket.send_json({"id": 1, "type": f"config/{kind}_registry/list"})
        reply = await socket.receive_json()
        if not reply["success"]:
            raise CheckFailed(f"no {kind} registry")
        return len(reply["result"])


async def wait_for_nodes(
    fetch: Callable[[], Awaitable[list[int]]], wanted: set[int], timeout: float, pause: float = 5
) -> int:
    """Wait until the Matter Server lists every wanted node."""
    end = time.monotonic() + timeout
    while True:
        try:
            nodes = set(await fetch())
        except Exception as err:  # the server can still start
            problem = f"no answer: {type(err).__name__}"
        else:
            if not (missing := len(wanted - nodes)):
                return len(nodes)
            problem = f"{missing} of {len(wanted)} nodes are missing"
        if time.monotonic() > end:
            raise CheckFailed(problem)
        await asyncio.sleep(pause)


class HomeAssistant:
    """The API of the restored instance."""

    def __init__(self, session, port: int) -> None:
        self.session = session
        self.port = port
        self.auth = json.loads((STORAGE / "auth").read_text())
        self.base = ""

    async def get(self, path: str, **params: str):
        """Return the JSON of an API path. Each request signs a new token."""
        token = admin_token(self.auth, int(time.time()))
        async with self.session.get(
            f"{self.base}/api/{path}",
            params=params,
            headers={"Authorization": f"Bearer {token}"},
        ) as response:
            response.raise_for_status()
            return await response.json()

    async def wait_until_running(self) -> dict:
        """Wait for the end of the start and return the configuration."""
        import aiohttp

        end = time.monotonic() + START_TIMEOUT
        state = "no answer"
        while time.monotonic() < end:
            # The certificate in the backup belongs to the real host name
            for scheme in ("https", "http"):
                self.base = f"{scheme}://127.0.0.1:{self.port}"
                try:
                    config = await self.get("config")
                except aiohttp.ClientResponseError as err:
                    state = f"HTTP status {err.status}"
                except (aiohttp.ClientError, TimeoutError):
                    continue
                else:
                    state = config["state"]
                    if state == "RUNNING":
                        return config
                break
            await asyncio.sleep(5)
        raise CheckFailed(f"not running after {START_TIMEOUT // 60} minutes: {state}")


async def matter_server_nodes(session) -> list[int]:
    """Ask the Matter Server for its nodes."""
    async with session.ws_connect(MATTER_URL, max_msg_size=0) as socket:
        await socket.send_json({"message_id": "nodes", "command": "get_nodes"})
        async for message in socket:
            data = json.loads(message.data)
            if data.get("message_id") == "nodes":
                if "result" not in data:
                    raise CheckFailed(f"Matter Server error {data.get('error_code')}")
                return [node["node_id"] for node in data["result"]]
    raise CheckFailed("Matter Server closed the connection")


async def main() -> int:
    """Run all checks."""
    import aiohttp

    expected = json.loads(Path("/work/expected.json").read_text())
    date = datetime.fromisoformat(expected["date"])

    async with aiohttp.ClientSession(
        connector=aiohttp.TCPConnector(ssl=False), timeout=aiohttp.ClientTimeout(total=60)
    ) as session:
        ha = HomeAssistant(session, expected["port"])

        async def age() -> str:
            return check_age(expected["date"], datetime.now(UTC))

        async def running() -> str:
            config = await ha.wait_until_running()
            if config["recovery_mode"] or config["safe_mode"]:
                raise CheckFailed("Home Assistant is in recovery mode or safe mode")
            return f"Home Assistant {config['version']}, backup {expected['version']}"

        async def registries() -> str:
            result = []
            for name in ("devices", "entities"):
                kind = "device" if name == "devices" else "entity"
                token = admin_token(ha.auth, int(time.time()))
                actual = await registry_count(session.ws_connect, ha.base, token, kind)
                if not actual or not within(actual, expected[name], 0.02):
                    raise CheckFailed(f"{actual} {name}, expected {expected[name]}")
                result.append(f"{actual} {name}")
            return ", ".join(result)

        async def history() -> str:
            wanted = set(expected["history_entities"])
            states = await ha.get(
                f"history/period/{(date - WINDOW).isoformat()}",
                end_time=date.isoformat(),
                filter_entity_id=",".join(wanted),
                significant_changes_only="0",
                skip_initial_state="",
                minimal_response="",
                no_attributes="",
            )
            found = {item[0]["entity_id"] for item in states if item}
            if missing := len(wanted - found):
                raise CheckFailed(f"{missing} of {len(wanted)} entities have no history")
            return f"{len(wanted)} entities before the backup"

        async def matter_server() -> str:
            wanted = set(expected["matter_nodes"])
            if not wanted:
                raise CheckFailed("the backup has no Matter devices")
            count = await wait_for_nodes(
                lambda: matter_server_nodes(session), wanted, MATTER_TIMEOUT
            )
            return f"{count} nodes"

        async def matter_integration() -> str:
            end = time.monotonic() + MATTER_TIMEOUT
            while True:
                entries = await ha.get("config/config_entries/entry", domain="matter")
                states = sorted({entry["state"] for entry in entries})
                if "loaded" in states:
                    return "loaded"
                if time.monotonic() > end:
                    raise CheckFailed(f"state {', '.join(states) or 'none'}")
                await asyncio.sleep(5)

        async def thread() -> str:
            pan_id = extended_pan_id(json.loads((STORAGE / "thread.datasets").read_text()))
            files = [item for item in Path("/otbr/thread").rglob("*") if item.is_file()]
            if not any(pan_id in item.read_bytes() for item in files):
                raise CheckFailed(f"the network is in none of {len(files)} files")
            return "the network of Home Assistant is in the data"

        async def esphome() -> str:
            files = [
                item for item in Path("/config/esphome").glob("*.yaml") if item.name != "secrets.yaml"
            ]
            if not files:
                raise CheckFailed("no device files")
            return f"{len(files)} device files"

        code = await run_checks(
            [
                ("age", age),
                ("running", running),
                ("registries", registries),
                ("history", history),
                ("matter-server", matter_server),
                ("matter-integration", matter_integration),
                ("thread", thread),
                ("esphome", esphome),
            ]
        )

        # Many integrations need the network, so this does not fail the test
        try:
            entries = await ha.get("config/config_entries/entry")
        except (aiohttp.ClientError, TimeoutError) as err:
            print(f"INFO integrations: {type(err).__name__}")
        else:
            states = Counter(entry["state"] for entry in entries)
            print(f"INFO integrations: {dict(sorted(states.items()))}")
            domains = sorted({e["domain"] for e in entries if e["state"] != "loaded"})
            print(f"INFO not loaded: {', '.join(domains)}")
    print("The restore test passed" if code == 0 else "The restore test failed", flush=True)
    return code


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
