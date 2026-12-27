"""Tests of the download step of the Home Assistant restore test."""

import asyncio
import io
import json
from pathlib import Path
import sys
import tarfile
import tempfile
import unittest

APP = Path(__file__).parents[3] / "kubernetes/apps/home-assistant-restore/restore-test/app"
sys.path.insert(0, str(APP / "resources"))

import download  # noqa: E402


def tar_bytes(names=("./backup.json", "./homeassistant.tar.gz")) -> bytes:
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w") as tar:
        for name in names:
            data = b"x" * 20000
            info = tarfile.TarInfo(name)
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    return buffer.getvalue()


class FakeSftp:
    """Serves files from a dictionary."""

    def __init__(self, files: dict[str, bytes], reported: int | None = None):
        self.files = files
        self.reported = reported

    async def getsize(self, remote: str) -> int:
        return len(self.files[remote]) if self.reported is None else self.reported

    async def get(self, remote: str, local: str) -> None:
        Path(local).write_bytes(self.files[remote])

    async def listdir(self, path: str) -> list[str]:
        return [name.rsplit("/", 1)[1] for name in self.files]

    def open(self, remote: str, mode: str):
        return FakeFile(self.files[remote])


class FakeFile:
    def __init__(self, data: bytes):
        self.data = data

    async def __aenter__(self):
        return self

    async def __aexit__(self, *_):
        return None

    async def read(self) -> bytes:
        return self.data


def metadata(name: str, backup_id: str, date: str) -> dict:
    # The path belongs to the account that writes the backups
    return {"file_path": f"/other/{name}", "metadata": {"backup_id": backup_id, "date": date}}


class NewestTest(unittest.TestCase):
    def test_newest_uses_date_with_time_zone(self):
        a = metadata("a.tar", "a", "2026-12-27T04:47:49+01:00")
        b = metadata("b.tar", "b", "2026-12-27T04:00:00+00:00")
        self.assertIs(download.newest([a, b]), b)

    def test_newest_without_metadata_fails(self):
        with self.assertRaisesRegex(SystemExit, "no complete backup"):
            download.newest([])


class FileTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.dir = Path(directory.name)
        self.target = self.dir / "backup.tar"

    def test_verify_tar_accepts_complete_file(self):
        self.target.write_bytes(tar_bytes())
        download.verify_tar(self.target)

    def test_verify_tar_rejects_truncated_file(self):
        data = tar_bytes()
        self.target.write_bytes(data[: len(data) // 2])
        with self.assertRaises(tarfile.TarError):
            download.verify_tar(self.target)

    def test_verify_tar_rejects_truncated_last_member(self):
        # Cut inside the data of the last member, after its header
        self.target.write_bytes(tar_bytes()[:30000])
        with self.assertRaises(tarfile.TarError):
            download.verify_tar(self.target)

    def test_verify_tar_needs_backup_json(self):
        self.target.write_bytes(tar_bytes(["./other"]))
        with self.assertRaisesRegex(tarfile.TarError, "backup.json"):
            download.verify_tar(self.target)

    def test_fetch_rejects_truncated_file(self):
        data = tar_bytes()
        sftp = FakeSftp({"/r/new.tar": data[: len(data) // 2]})
        with self.assertRaises(tarfile.TarError):
            asyncio.run(download.fetch(sftp, "/r/new.tar", self.target))

    def test_fetch_rejects_other_size(self):
        sftp = FakeSftp({"/r/new.tar": tar_bytes()}, reported=5)
        with self.assertRaisesRegex(SystemExit, "size"):
            asyncio.run(download.fetch(sftp, "/r/new.tar", self.target))

    def sftp_with_partial_upload(self) -> FakeSftp:
        old = metadata("old.tar", "old", "2026-12-26T05:00:00+01:00")
        new = metadata("new.tar", "new", "2026-12-27T05:00:00+01:00")
        return FakeSftp(
            {
                "/home/old.tar": b"old backup",
                "/home/.old.metadata.json": json.dumps(old).encode(),
                "/home/new.tar": tar_bytes(),
                "/home/.new.metadata.json": json.dumps(new).encode(),
                "/home/zz-partial.tar": b"partial upload without metadata",
            }
        )

    def test_download_newest_ignores_partial_upload(self):
        asyncio.run(download.download_newest(self.sftp_with_partial_upload(), "/home", self.target))
        self.assertEqual(self.target.read_bytes(), tar_bytes())


if __name__ == "__main__":
    unittest.main()
