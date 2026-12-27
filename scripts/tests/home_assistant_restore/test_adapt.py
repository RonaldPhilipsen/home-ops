"""Tests of the adapt step of the Home Assistant restore test."""

import copy
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest

APP = Path(__file__).parents[3] / "kubernetes/apps/home-assistant-restore/restore-test/app"
sys.path.insert(0, str(APP / "resources"))

import adapt  # noqa: E402

SUN = {"domain": "sun", "data": {}}
SFTP = {
    "domain": "sftp_storage",
    "data": {"host": "u1-sub2.your-storagebox.de", "password": "secret"},
}
MATTER = {
    "domain": "matter",
    "data": {
        "url": "ws://core-matter-server:5580/ws",
        "use_addon": True,
        "integration_created_addon": True,
    },
}


def entries(*items: dict) -> dict:
    return copy.deepcopy({"version": 1, "data": {"entries": list(items)}})


def device(*identifiers: list[str]) -> dict:
    return {"identifiers": [list(item) for item in identifiers]}


class MatterEntryTest(unittest.TestCase):
    def test_matter_entry_becomes_local(self):
        data = adapt.adapt_matter_entry(entries(MATTER))["data"]["entries"][0]["data"]
        self.assertEqual(data["url"], "ws://127.0.0.1:5580/ws")
        self.assertFalse(data["use_addon"])
        self.assertFalse(data["integration_created_addon"])

    def test_other_entries_do_not_change(self):
        out = adapt.adapt_matter_entry(entries(SUN, MATTER))
        self.assertEqual(out["data"]["entries"][0], SUN)

    def test_no_matter_entry_fails(self):
        with self.assertRaisesRegex(SystemExit, "no Matter entry"):
            adapt.adapt_matter_entry(entries(SUN))


class StorageBoxLoginTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.storage = Path(directory.name)

    def write(self, *items: dict) -> Path:
        path = self.storage / "core.config_entries"
        path.write_text(json.dumps(entries(*items)))
        return path

    def test_sftp_entry_and_key_file_are_removed(self):
        path = self.write(SUN, SFTP)
        key = self.storage / "sftp_storage" / ".entry_sftp_storage_pkey"
        key.parent.mkdir()
        key.write_text("private key")
        adapt.remove_storage_box_login(self.storage)
        self.assertEqual(json.loads(path.read_text()), entries(SUN))
        self.assertFalse(key.parent.exists())

    def test_storage_box_entry_of_another_integration_is_removed(self):
        path = self.write(SUN, {**SFTP, "domain": "new_name"})
        adapt.remove_storage_box_login(self.storage)
        self.assertEqual(json.loads(path.read_text()), entries(SUN))

    def test_backup_without_login_passes(self):
        path = self.write(SUN)
        adapt.remove_storage_box_login(self.storage)
        self.assertEqual(json.loads(path.read_text()), entries(SUN))


class MatterNodesTest(unittest.TestCase):
    def test_matter_nodes_ignores_bridged_and_other_devices(self):
        fabric = "00000000000000FF"
        registry = {
            "data": {
                "devices": [
                    device(
                        ["matter", f"deviceid_{fabric}-000000000000000A-MatterNodeDevice"],
                        ["matter", "serial_123"],
                    ),
                    device(["matter", f"deviceid_{fabric}-000000000000000A-3"]),
                    device(["matter", f"deviceid_{fabric}-000000000000000A-4"]),
                    device(["hue", "abc"]),
                ]
            }
        }
        self.assertEqual(adapt.matter_nodes(registry), [10])


class DatabaseTest(unittest.TestCase):
    END = 1_800_000_000.0

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "home-assistant_v2.db"

    def fill(self, rows: dict[str, float]):
        db = sqlite3.connect(self.path)
        db.execute("CREATE TABLE states_meta (metadata_id INTEGER, entity_id TEXT)")
        db.execute(
            "CREATE TABLE states (state_id INTEGER PRIMARY KEY, metadata_id INTEGER,"
            " entity_id TEXT, last_updated_ts REAL)"  # entity_id is an old, empty column
        )
        for number, (entity, when) in enumerate(rows.items()):
            db.execute("INSERT INTO states_meta VALUES (?, ?)", (number, entity))
            db.execute(
                "INSERT INTO states (metadata_id, last_updated_ts) VALUES (?, ?)",
                (number, when),
            )
        db.commit()
        db.close()

    def test_recent_entities_reads_only_the_window(self):
        self.fill(
            {
                "sensor.inside": self.END - 60,
                "sensor.old": self.END - 3 * 3600,
                "sensor.after": self.END + 60,
            }
        )
        self.assertEqual(adapt.recent_entities(self.path, self.END), ["sensor.inside"])

    def test_recent_entities_returns_at_most_20(self):
        self.fill({f"sensor.s{i}": self.END - i for i in range(1, 40)})
        self.assertEqual(len(adapt.recent_entities(self.path, self.END)), 20)

    def test_recent_entities_empty_window_fails(self):
        self.fill({"sensor.old": self.END - 3 * 3600})
        with self.assertRaisesRegex(SystemExit, "no history"):
            adapt.recent_entities(self.path, self.END)

    def test_damaged_database_fails(self):
        self.fill({f"sensor.s{i}": self.END - i for i in range(1, 3000)})
        data = bytearray(self.path.read_bytes())
        data[8192:12288] = b"\xff" * 4096
        self.path.write_bytes(data)
        with self.assertRaisesRegex(SystemExit, "database"):
            adapt.check_database(self.path)

    def test_good_database_passes(self):
        self.fill({"sensor.a": self.END})
        adapt.check_database(self.path)


if __name__ == "__main__":
    unittest.main()
