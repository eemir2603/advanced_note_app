"""
Domain models — plain dataclasses, zero dependencies on Qt or sqlite3.

WHY plain dataclasses instead of, say, dicts or Qt objects:
This is the object that flows through EVERY layer: repository -> manager ->
UI. If it were a raw dict, typos in key names (`note["titel"]`) would only
fail at runtime deep in the app. A dataclass gives autocomplete + type
checking. And keeping it Qt-free means core/note_manager.py is fully
unit-testable without ever importing PySide6.

We'll add Folder, Tag, ChecklistItem, Reminder to this file as we build
those features in later steps - no need to define them before we need them.
"""

from dataclasses import dataclass, field
from datetime import datetime


@dataclass
class Folder:
    id: int | None
    name: str
    parent_id: int | None = None
    created_at: datetime = field(default_factory=datetime.now)


@dataclass
class Tag:
    id: int | None
    name: str
    color: str | None = None


@dataclass
class ChecklistItem:
    id: int | None
    note_id: int
    text: str
    is_checked: bool = False
    position: int = 0


@dataclass
class Reminder:
    id: int | None
    note_id: int
    trigger_time: datetime
    recurrence_rule: str | None = None   # None | "daily" | "weekly" | "monthly"
    is_active: bool = True
    snoozed_until: datetime | None = None


@dataclass
class Note:
    id: int | None
    title: str
    content: str = ""
    folder_id: int | None = None
    is_pinned: bool = False
    is_encrypted: bool = False
    note_type: str = "text"          # "text" | "checklist" (enforced properly in Step 6)
    created_at: datetime = field(default_factory=datetime.now)
    updated_at: datetime = field(default_factory=datetime.now)

