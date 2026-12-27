"""Make a synthetic encrypted backup with the layout of Home Assistant OS.

Usage: make_backup.py <target.tar> <version> <config> <matter data> <otbr data> <ssl>
The password comes from BACKUP_PASSWORD. The other arguments are folders.
"""

from datetime import UTC, datetime
import io
import json
import os
from pathlib import Path
import sys
import tarfile
import tempfile

APPS = {"core_matter_server": "9.4.0", "core_openthread_border_router": "3.5.0"}


def make_backup(
    path: Path,
    password: str,
    version: str,
    config: Path,
    apps: dict[str, Path],
    ssl: Path,
    date: datetime | None = None,
) -> None:
    """Write the backup."""
    import securetar

    meta = {
        "slug": "synthetic",
        "name": "Synthetic",
        "date": (date or datetime.now(UTC)).isoformat(),
        "type": "partial",
        "protected": True,
        "compressed": True,
        "homeassistant": {"version": version, "exclude_database": False},
        "addons": [{"slug": slug, "version": APPS[slug]} for slug in apps],
        "folders": ["ssl", "share"],
    }
    with tempfile.TemporaryDirectory() as empty, securetar.SecureTarArchive(
        path, "w", password=password
    ) as outer:
        parts = [("homeassistant", config, "data")]
        parts += [(slug, data, "data") for slug, data in apps.items()]
        parts += [("ssl", ssl, "."), ("share", Path(empty), ".")]
        for name, source, arcname in parts:
            with outer.create_tar(f"./{name}.tar.gz", gzip=True) as inner:
                if arcname == "data":
                    info = tarfile.TarInfo("./meta.json")
                    inner.addfile(info, io.BytesIO())
                inner.add(source, arcname=arcname)
        data = json.dumps(meta).encode()
        info = tarfile.TarInfo("./backup.json")
        info.size = len(data)
        outer.tar.addfile(info, io.BytesIO(data))


if __name__ == "__main__":
    target, version, config, matter, otbr, ssl = sys.argv[1:]
    make_backup(
        Path(target),
        os.environ["BACKUP_PASSWORD"],
        version,
        Path(config),
        dict(zip(APPS, (Path(matter), Path(otbr)), strict=True)),
        Path(ssl),
    )
