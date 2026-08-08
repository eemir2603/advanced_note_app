"""
AppSettings — tiny JSON-backed key/value store for app preferences that
should survive restarts (currently just the chosen theme).

WHY a whole class for what's basically one setting right now:
Settings only ever grow (window size/position, default note type, autosave
interval, etc.) - a class with get/set/save gives every future preference
a home without needing a redesign. It's a few extra lines today to avoid
a rewrite later.

WHY JSON in a plain file instead of a `settings` table in SQLite:
App preferences aren't really "data" the way notes are - they don't need
FTS search, foreign keys, or transactions. A small JSON file next to the
database is simpler to read, edit by hand if needed, and doesn't add
schema/migration overhead for something this lightweight.
"""

import json
from pathlib import Path

import config

SETTINGS_PATH = config.DATA_DIR / "settings.json"

DEFAULTS = {
    "theme": "dark",
}


class AppSettings:
    def __init__(self, path: Path = SETTINGS_PATH):
        self._path = path
        self._data = dict(DEFAULTS)
        self._load()

    def _load(self) -> None:
        if self._path.exists():
            try:
                self._data.update(json.loads(self._path.read_text()))
            except (json.JSONDecodeError, OSError):
                pass  # corrupted or unreadable settings file -> fall back to defaults

    def save(self) -> None:
        self._path.parent.mkdir(parents=True, exist_ok=True)
        self._path.write_text(json.dumps(self._data, indent=2))

    def get_theme(self) -> str:
        return self._data.get("theme", DEFAULTS["theme"])

    def set_theme(self, theme_name: str) -> None:
        self._data["theme"] = theme_name
        self.save()

