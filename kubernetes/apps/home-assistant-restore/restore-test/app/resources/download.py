"""Copy the newest complete Home Assistant backup from the Storage Box.

Home Assistant writes the metadata file of a backup only after the complete
archive. An archive without a metadata file is a broken upload.
"""

import asyncio
from datetime import datetime
import json
import os
from pathlib import Path, PurePosixPath
import tarfile

BACKUP = Path("/backup/backup.tar")


def newest(metadata: list[dict]) -> dict:
    """Return the metadata of the newest backup."""
    if not metadata:
        raise SystemExit("FAIL download: no complete backup on the Storage Box")
    return max(metadata, key=lambda item: datetime.fromisoformat(item["metadata"]["date"]))


def verify_tar(path: Path) -> None:
    """Read the archive to its end. A truncated file raises TarError."""
    with tarfile.open(path, mode="r:") as tar:
        names = {os.path.normpath(member.name) for member in tar}
    if "backup.json" not in names:
        raise tarfile.TarError("the archive has no backup.json")


async def fetch(sftp, remote: str, target: Path) -> None:
    """Download a file and make sure that it is complete."""
    await sftp.get(remote, str(target))
    size, expected = target.stat().st_size, await sftp.getsize(remote)
    if size != expected:
        raise SystemExit(f"FAIL download: size is {size}, expected {expected}")
    verify_tar(target)


async def download_newest(sftp, remote_dir: str, target: Path) -> None:
    """Download the newest complete backup to the target."""
    metadata = []
    for name in await sftp.listdir(remote_dir):
        if name.startswith(".") and name.endswith(".metadata.json"):
            async with sftp.open(f"{remote_dir}/{name}", "rb") as file:
                metadata.append(json.loads(await file.read()))
    backup = newest(metadata)
    # The path in the metadata belongs to the account that writes the backups
    name = PurePosixPath(backup["file_path"]).name
    await fetch(sftp, f"{remote_dir}/{name}", target)
    print(f"Downloaded {target.stat().st_size} bytes, backup of {backup['metadata']['date']}")


async def main() -> None:
    """Connect with the read-only account and download the backup."""
    import asyncssh

    async with asyncssh.connect(
        os.environ["SFTP_HOST"],
        port=int(os.environ.get("SFTP_PORT", "23")),
        username=os.environ["SFTP_USERNAME"],
        password=os.environ["SFTP_PASSWORD"],
        # Only the password: a key would also open the account that can write
        client_keys=None,
        known_hosts=os.environ["SFTP_KNOWN_HOSTS_FILE"],
        keepalive_interval=30,
    ) as connection:
        async with connection.start_sftp_client() as sftp:
            await download_newest(sftp, os.environ["SFTP_PATH"].rstrip("/"), BACKUP)


if __name__ == "__main__":
    asyncio.run(main())
