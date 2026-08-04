"""
Application entrypoint.

WHY main.py stays this thin:
This file's only job is to build the dependency chain (Database ->
NoteRepository -> NoteManager -> MainWindow) and start the Qt event loop.
It should NEVER contain business logic - if you find yourself writing
"if note.is_pinned" here, that logic belongs in core/note_manager.py
instead.

WHY the wiring happens here and nowhere else:
This is the ONE place in the whole app that knows about every layer at
once (db, core, ui). Every other file only knows about the layer directly
below it. That's what makes each layer independently testable - and it
means "how is everything connected" has exactly one place to look.
"""

import sys

from PySide6.QtWidgets import QApplication

import config
from core.note_manager import NoteManager
from db.database import Database
from db.repositories.note_repository import NoteRepository
from ui.main_window import MainWindow


def ensure_data_dir_exists() -> None:
    """Create the app's data folder on first run. Lives here (not in
    config.py) because config.py should only compute paths, never perform
    filesystem side effects - that keeps it safe to import from tests."""
    config.DATA_DIR.mkdir(parents=True, exist_ok=True)


def main() -> None:
    ensure_data_dir_exists()

    database = Database()  # defaults to the real on-disk DB from config.py
    database.connect()
    note_repository = NoteRepository(database.connect())
    note_manager = NoteManager(note_repository)

    app = QApplication(sys.argv)
    window = MainWindow(note_manager)
    window.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()