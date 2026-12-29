"""Write the settings that live in Git into the config.yaml of Bazarr.

Runs before every start. All other settings (languages, providers) belong to the
web page of Bazarr and stay as they are.
"""

import os
import sys

sys.path.insert(0, "/app/bin/libs")  # Bazarr ships its own PyYAML
import yaml  # noqa: E402

PATH = "/config/config/config.yaml"


def arr(name):
    return {
        "ip": f"{name}.media.svc.cluster.local",
        "port": 9898,
        "ssl": True,
        "base_url": "/",
        "apikey": os.environ[f"{name.upper()}_API_KEY"],
    }


SETTINGS = {
    # The gateway does the login (Authelia)
    "auth": {"type": None},
    "analytics": {"enabled": False},
    "general": {"use_sonarr": True, "use_radarr": True, "auto_update": False},
    "sonarr": arr("sonarr"),
    "radarr": arr("radarr"),
}

os.makedirs(os.path.dirname(PATH), exist_ok=True)
config = {}
if os.path.exists(PATH):
    with open(PATH, encoding="utf-8") as file:
        config = yaml.safe_load(file) or {}

for section, values in SETTINGS.items():
    config[section] = {**(config.get(section) or {}), **values}

# A crash halfway must not leave a broken file
with open(PATH + ".new", "w", encoding="utf-8") as file:
    yaml.safe_dump(config, file)
os.replace(PATH + ".new", PATH)
print("Settings written:", ", ".join(SETTINGS))
