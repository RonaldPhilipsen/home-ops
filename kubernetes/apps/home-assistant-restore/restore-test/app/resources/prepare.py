"""Decrypt the backup and write the restore instruction for Home Assistant.

Home Assistant restores its own configuration and database. It does not
restore apps or folders, so this script extracts the parts that the test needs.
"""

import json
import os
from pathlib import Path
import re
import shutil

BACKUP = Path("/backup/backup.tar")
# The whole volume. The other containers mount the folders in it. This script
# creates the folders, so that its user owns them. The kubelet would create
# them for root, and then neither this script nor the restore of Home
# Assistant can set their times.
DATA = Path("/data")
CONFIG = DATA / "config"
WORK = DATA / "work"

# Archive in the backup, folder in the archive, target
EXTRACT = (
    ("core_matter_server", "data", DATA / "matter"),
    ("core_openthread_border_router", "data", DATA / "otbr"),
    ("ssl", ".", DATA / "ssl"),
)


def version_key(version: str) -> tuple:
    """Sort key of a Home Assistant version. A beta is older than its release."""
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)(?:b(\d+))?.*", version)
    if not match:
        raise SystemExit(f"FAIL prepare: unknown version {version}")
    year, month, patch, beta = match.groups()
    return int(year), int(month), int(patch), int(beta) if beta else float("inf")


def check_version(backup: str, image: str) -> None:
    """Home Assistant refuses a backup of a newer version."""
    if version_key(backup) > version_key(image):
        raise SystemExit(
            f"FAIL prepare: the backup is from Home Assistant {backup}, but the"
            f" image is {image}. Update the image."
        )


def copy_content(source: Path, target: Path) -> int:
    """Copy the content of a folder and return the number of files."""
    shutil.copytree(source, target, dirs_exist_ok=True, symlinks=True)
    return sum(1 for item in target.rglob("*") if item.is_file())


def main() -> None:
    """Prepare the folders of the other containers."""
    from homeassistant.const import __version__ as image_version
    import securetar

    password = os.environ["BACKUP_PASSWORD"]
    tmp = Path(os.environ["TMPDIR"])
    for folder in (CONFIG, WORK, tmp):
        folder.mkdir(parents=True, exist_ok=True)

    with securetar.SecureTarArchive(BACKUP, "r") as outer:
        members = {os.path.normpath(item.name): item for item in outer.tar.getmembers()}
        meta = json.load(outer.tar.extractfile(members["backup.json"]))
        version = meta["homeassistant"]["version"]
        check_version(version, image_version)
        suffix = ".tar.gz" if meta["compressed"] else ".tar"

        def open_part(name: str) -> securetar.SecureTarFile:
            if (member := members.get(name + suffix)) is None:
                raise SystemExit(f"FAIL prepare: the backup has no {name}")
            return securetar.SecureTarFile(
                fileobj=outer.tar.extractfile(member),
                gzip=meta["compressed"],
                password=password,
            )

        for name, folder, target in EXTRACT:
            with open_part(name) as part:
                part.extractall(path=tmp / name, filter="tar")
            print(f"{name}: {copy_content(tmp / name / folder, target)} files")
            shutil.rmtree(tmp / name)

        # The test does not use this folder. Read it to its end, because a
        # damaged archive must fail.
        with open_part("share") as part:
            print(f"share: {sum(1 for _ in part)} entries")

    (WORK / "backup.json").write_text(json.dumps({"version": version, "date": meta["date"]}))
    instruction = CONFIG / ".HA_RESTORE"
    instruction.touch(mode=0o600)
    instruction.write_text(
        json.dumps(
            {
                "path": str(BACKUP),
                "password": password,
                "remove_after_restore": False,
                "restore_database": True,
                "restore_homeassistant": True,
            }
        )
    )
    print(f"The backup is from Home Assistant {version}, {meta['date']}")


if __name__ == "__main__":
    try:
        main()
    except Exception as err:  # the message can hold file names, the type is enough
        raise SystemExit(f"FAIL prepare: {type(err).__name__}") from None
