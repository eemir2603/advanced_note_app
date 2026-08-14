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
    "recent_note_ids": [],
}

MAX_RECENT_NOTES = 15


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

    def get_recent_note_ids(self) -> list[int]:
        """Most recently opened first."""
        return list(self._data.get("recent_note_ids", []))

    def add_recent_note(self, note_id: int) -> None:
        """Pushes note_id to the front of the recent list, de-duplicating
        (re-opening a note that's already in the list just moves it to the
        top rather than creating a second entry) and capping the list so
        it doesn't grow forever."""
        recent = [nid for nid in self.get_recent_note_ids() if nid != note_id]
        recent.insert(0, note_id)
        self._data["recent_note_ids"] = recent[:MAX_RECENT_NOTES]
        self.save()

    def remove_recent_note(self, note_id: int) -> None:
        """Called when a note is deleted, so the recent list doesn't keep
        pointing at a note_id that no longer exists."""
        recent = [nid for nid in self.get_recent_note_ids() if nid != note_id]
        self._data["recent_note_ids"] = recent
        self.save()

