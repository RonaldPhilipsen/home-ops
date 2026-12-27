"""Adapt the restored configuration to a container and record what to expect.

This runs after the restore and before Home Assistant starts, so the numbers
come from the backup and not from the running instance.
"""

from datetime import datetime
import json
from pathlib import Path
import re
import shutil
import sqlite3

CONFIG = Path("/config")
STORAGE = CONFIG / ".storage"
DATABASE = CONFIG / "home-assistant_v2.db"
WORK = Path("/work")
WINDOW = 2 * 3600
# Home Assistant removes the devices of these integrations in a container: the
# apps of the Supervisor and the board of the Yellow
SUPERVISOR = {"hassio", "homeassistant_yellow"}
MATTER_NODE = re.compile(r"deviceid_[0-9A-F]+-([0-9A-F]+)-MatterNodeDevice")


def adapt_matter_entry(entries: dict) -> dict:
    """Connect the Matter integration to the server in this pod.

    With use_addon, the integration asks the Supervisor to start the app. A
    container has no Supervisor.
    """
    found = [
        entry["data"]
        for entry in entries["data"]["entries"]
        if entry["domain"] == "matter" and "url" in entry["data"]
    ]
    if not found:
        raise SystemExit("FAIL adapt: the backup has no Matter entry")
    for data in found:
        data["url"] = "ws://127.0.0.1:5580/ws"
        data["use_addon"] = False
        data["integration_created_addon"] = False
    return entries


def remove_storage_box_login(storage: Path) -> None:
    """Remove the login that Home Assistant uses to write its offsite backups.

    The network rule of the pod allows the Storage Box, because the download
    needs it. This login can write there and delete the real backups.
    """
    path = storage / "core.config_entries"
    entries = json.loads(path.read_text())
    entries["data"]["entries"] = [
        entry
        for entry in entries["data"]["entries"]
        if entry["domain"] != "sftp_storage" and "your-storagebox.de" not in json.dumps(entry)
    ]
    path.write_text(json.dumps(entries))
    # The integration keeps an uploaded SSH key here
    shutil.rmtree(storage / "sftp_storage", ignore_errors=True)
    if (storage / "sftp_storage").exists():
        raise SystemExit("FAIL adapt: cannot remove the login of the Storage Box")


def http_port(storage: Path) -> int:
    """Return the port on which the restored Home Assistant listens."""
    path = storage / "http"
    data = json.loads(path.read_text())["data"] if path.exists() else {}
    return (data.get("stable") or {}).get("server_port", 8123)


def all_devices(registry: dict) -> list[dict]:
    """Return the devices that Home Assistant lists: also the parts of a device."""
    return registry["data"]["devices"] + registry["data"].get("child_devices", [])


def count_items(items: list[dict], entries: dict) -> int:
    """Count the devices or entities that Home Assistant keeps in a container."""
    kept = {
        entry["entry_id"]
        for entry in entries["data"]["entries"]
        if entry["domain"] not in SUPERVISOR
    }
    return sum(1 for item in items if item["config_entry_id"] in kept | {None})


def matter_nodes(device_registry: dict) -> list[int]:
    """Return the node IDs of the Matter devices, without bridged devices."""
    nodes = {
        int(match[1], 16)
        for device in device_registry["data"]["devices"]
        for identifier in device["identifiers"]
        if identifier[0] == "matter" and (match := MATTER_NODE.fullmatch(identifier[1]))
    }
    return sorted(nodes)


def check_database(path: Path) -> None:
    """Make sure that the database is not damaged."""
    try:
        db = sqlite3.connect(path)
        try:
            result = db.execute("PRAGMA quick_check(1)").fetchone()[0]
        finally:
            db.close()
    except sqlite3.DatabaseError as err:
        result = type(err).__name__
    if result != "ok":
        # The message of SQLite can contain data, so do not print it
        raise SystemExit("FAIL adapt: the database is damaged")


def recent_entities(path: Path, end: float) -> list[str]:
    """Return at most 20 entities with a state in the two hours before the backup."""
    db = sqlite3.connect(path)
    try:
        rows = db.execute(
            "SELECT DISTINCT states_meta.entity_id FROM states JOIN states_meta USING (metadata_id)"
            " WHERE last_updated_ts BETWEEN ? AND ? LIMIT 20",
            (end - WINDOW, end),
        ).fetchall()
    finally:
        db.close()
    if not rows:
        raise SystemExit("FAIL adapt: no history in the two hours before the backup")
    return [row[0] for row in rows]


def main() -> None:
    """Check the restore and write /work/expected.json."""
    result_file = CONFIG / ".HA_RESTORE_RESULT"
    if not result_file.exists():
        raise SystemExit("FAIL adapt: Home Assistant did not finish the restore")
    result = json.loads(result_file.read_text())
    if result["success"] is not True:
        raise SystemExit(f"FAIL adapt: Home Assistant restore: {result['error_type']}")

    remove_storage_box_login(STORAGE)
    entries_file = STORAGE / "core.config_entries"
    entries = adapt_matter_entry(json.loads(entries_file.read_text()))
    entries_file.write_text(json.dumps(entries))

    check_database(DATABASE)
    backup = json.loads((WORK / "backup.json").read_text())
    devices = json.loads((STORAGE / "core.device_registry").read_text())
    entities = json.loads((STORAGE / "core.entity_registry").read_text())
    expected = {
        **backup,
        "port": http_port(STORAGE),
        "devices": count_items(all_devices(devices), entries),
        "entities": count_items(entities["data"]["entities"], entries),
        "matter_nodes": matter_nodes(devices),
        "history_entities": recent_entities(
            DATABASE, datetime.fromisoformat(backup["date"]).timestamp()
        ),
    }
    (WORK / "expected.json").write_text(json.dumps(expected))
    print(
        f"The backup has {expected['devices']} devices, {expected['entities']} entities"
        f" and {len(expected['matter_nodes'])} Matter nodes"
    )


if __name__ == "__main__":
    try:
        main()
    except Exception as err:  # the message can hold private data
        raise SystemExit(f"FAIL adapt: {type(err).__name__}") from None
