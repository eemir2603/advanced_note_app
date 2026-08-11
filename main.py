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
from core.checklist_manager import ChecklistManager
from core.folder_manager import FolderManager
from core.note_manager import NoteManager
from core.reminder_manager import ReminderManager
from core.security.auth import MasterPasswordManager
from core.tag_manager import TagManager
from db.database import Database
from db.repositories.checklist_repository import ChecklistRepository
from db.repositories.folder_repository import FolderRepository
from db.repositories.note_repository import NoteRepository
from db.repositories.reminder_repository import ReminderRepository
from db.repositories.tag_repository import TagRepository
from services.notification_service import NotificationService
from services.scheduler import ReminderScheduler
from ui import theme_manager
from ui.dialogs.password_dialog import PasswordDialog
from ui.main_window import MainWindow
from utils.settings import AppSettings


def ensure_data_dir_exists() -> None:
    """Create the app's data folder on first run. Lives here (not in
    config.py) because config.py should only compute paths, never perform
    filesystem side effects - that keeps it safe to import from tests."""
    config.DATA_DIR.mkdir(parents=True, exist_ok=True)


def unlock_at_startup(auth_manager: MasterPasswordManager) -> bytes | None:
    """If a master password has been set, prompt for it before the main
    window appears. WHY we don't just quit the app if the user cancels:
    a cancelled/skipped unlock still leaves the app fully usable for every
    unencrypted note - only encrypted ones stay inaccessible (shown as
    locked placeholders) until the user unlocks later from the Security
    menu. Forcing a full app exit here would be needlessly harsh for
    someone who, say, just wants to jot a quick unrelated note."""
    if not auth_manager.is_set():
        return None

    error_message = None
    while True:
        password = PasswordDialog.prompt_unlock(None, error_message=error_message)
        if password is None:
            return None  # cancelled - proceed locked, not quit
        key = auth_manager.verify_and_derive_key(password)
        if key is not None:
            return key
        error_message = "Incorrect password. Try again."


def main() -> None:
    ensure_data_dir_exists()

    database = Database()  # defaults to the real on-disk DB from config.py
    conn = database.connect()

    note_manager = NoteManager(NoteRepository(conn))
    folder_manager = FolderManager(FolderRepository(conn))
    tag_manager = TagManager(TagRepository(conn))
    checklist_manager = ChecklistManager(ChecklistRepository(conn))
    reminder_manager = ReminderManager(ReminderRepository(conn))
    auth_manager = MasterPasswordManager()

    notification_service = NotificationService()
    reminder_scheduler = ReminderScheduler(reminder_manager)
    settings = AppSettings()

    app = QApplication(sys.argv)
    theme_manager.apply_theme(app, settings.get_theme())

    encryption_key = unlock_at_startup(auth_manager)

    window = MainWindow(
        app,
        note_manager,
        folder_manager,
        tag_manager,
        checklist_manager,
        reminder_manager,
        notification_service,
        reminder_scheduler,
        settings,
        auth_manager,
        encryption_key,
    )
    window.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()


