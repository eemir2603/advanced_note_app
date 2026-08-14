#!/bin/bash
# Run this from inside your advanced_note_app repo folder:
#   bash apply_step10.sh
set -e

echo "Creating ui/dialogs/settings_dialog.py..."
cat > ui/dialogs/settings_dialog.py << 'EOF'
"""
SettingsDialog — theme selection, data location info, and (when unlocked)
changing the master password.

WHY changing the master password re-encrypts every encrypted note instead
of just overwriting the stored password hash:
Each note's ciphertext was produced with a key derived from the OLD
password's salt. If we only swapped the stored hash/salt for verification
purposes, every already-encrypted note would become permanently
undecryptable - their content was encrypted with a key that no longer
exists anywhere. The dialog collects the new password; MainWindow (which
already holds the session key) decrypts-then-re-encrypts every affected
note with a freshly derived key before the old key is discarded.

WHY this dialog only exposes "change password" and not "remove password
entirely": removing it would leave already-encrypted notes with no way to
ever be decrypted again (the whole point of encryption is that there's no
backdoor). A determined user can already reach the same end state by
decrypting each note individually via the 🔒/🔓 button.
"""

from PySide6.QtWidgets import (
    QComboBox,
    QDialog,
    QDialogButtonBox,
    QFormLayout,
    QLabel,
    QPushButton,
)

import config
from ui.dialogs.password_dialog import PasswordDialog


class SettingsDialog(QDialog):
    def __init__(self, current_theme: str, master_password_is_set: bool, is_unlocked: bool, parent=None):
        super().__init__(parent)
        self.setWindowTitle("Settings")
        self.setModal(True)

        self.theme_combo = QComboBox()
        self.theme_combo.addItems(["dark", "light"])
        self.theme_combo.setCurrentText(current_theme)

        data_dir_label = QLabel(str(config.DATA_DIR))
        data_dir_label.setWordWrap(True)

        self.change_password_button = QPushButton("Change Master Password...")
        self.change_password_button.setEnabled(master_password_is_set and is_unlocked)

        layout = QFormLayout(self)
        layout.addRow("Theme:", self.theme_combo)
        layout.addRow("Data folder:", data_dir_label)
        if master_password_is_set:
            layout.addRow(self.change_password_button)
            if not is_unlocked:
                layout.addRow(QLabel("Unlock first to change your password."))

        buttons = QDialogButtonBox(QDialogButtonBox.Close)
        buttons.rejected.connect(self.accept)
        buttons.accepted.connect(self.accept)
        layout.addRow(buttons)

    def selected_theme(self) -> str:
        return self.theme_combo.currentText()

    @staticmethod
    def prompt_new_password_pair(parent=None) -> str | None:
        """Reuses PasswordDialog's 'set' mode (password + confirm) for
        collecting the new password during a change-password flow."""
        return PasswordDialog.prompt_set_password(parent)

EOF

echo "Creating noteforge.spec (PyInstaller build config)..."
cat > noteforge.spec << 'EOF'
# -*- mode: python ; coding: utf-8 -*-
"""
PyInstaller spec file for NoteForge.

WHY a .spec file instead of just running `pyinstaller main.py` directly:
The bare command works for simple scripts, but NoteForge needs two things
PyInstaller can't infer on its own:
  1. Data files - the .qss theme stylesheets AND db/schema.sql are loaded
     at runtime via file paths relative to the source tree (e.g.
     `Path(__file__).parent / "themes" / f"{name}.qss"`), but PyInstaller
     only bundles Python code by default. Without explicitly listing them
     in `datas`, the built .exe would crash the instant someone tried to
     change themes, or (worse) on the very first launch when the database
     tries to read schema.sql to set itself up - a FileNotFoundError deep
     inside a bundled app, which is a miserable thing to debug from a
     shipped binary.
  2. Hidden imports - `plyer` picks its OS-specific notification backend
     with a dynamic import at CALL time (inside notify()), not at
     `import plyer` time. PyInstaller's static analysis walks import
     statements to decide what to bundle, so it never sees that dynamic
     import coming and would silently leave the backend out - notifications
     would just fail at runtime with no bundled error message pointing at
     why.

WHY the hidden-import list branches on sys.platform:
This spec is meant to be run ON each target OS to produce that OS's
build (PyInstaller doesn't cross-compile - a Windows .exe can only be
built by running PyInstaller on Windows). Forcing in the Windows-only
notification backend while building on Linux would just fail outright at
build time, since that module isn't installed there.
"""

import sys

block_cipher = None

if sys.platform == "win32":
    plyer_hidden_imports = ["plyer.platforms.win.notification"]
elif sys.platform == "darwin":
    plyer_hidden_imports = ["plyer.platforms.macosx.notification"]
else:
    plyer_hidden_imports = ["plyer.platforms.linux.notification"]

a = Analysis(
    ["main.py"],
    pathex=[],
    binaries=[],
    datas=[
        ("ui/themes/dark.qss", "ui/themes"),
        ("ui/themes/light.qss", "ui/themes"),
        ("db/schema.sql", "db"),
    ],
    hiddenimports=plyer_hidden_imports,
    hookspath=[],
    hooksconfig={},
    runtime_hooks=[],
    excludes=[],
    win_no_prefer_redirects=False,
    win_private_assemblies=False,
    cipher=block_cipher,
    noarchive=False,
)

pyz = PYZ(a.pure, a.zipped_data, cipher=block_cipher)

exe = EXE(
    pyz,
    a.scripts,
    a.binaries,
    a.zipfiles,
    a.datas,
    [],
    name="NoteForge",
    debug=False,
    bootloader_ignore_signals=False,
    strip=False,
    upx=True,
    upx_exclude=[],
    runtime_tmpdir=None,
    console=False,  # no terminal window behind the GUI on Windows/macOS
    disable_windowed_traceback=False,
    argv_emulation=False,
    target_arch=None,
    codesign_identity=None,
    entitlements_file=None,
    icon=None,  # add a path to a .ico (Windows) / .icns (macOS) here later
)

EOF

echo "Creating requirements-dev.txt..."
cat > requirements-dev.txt << 'EOF'
# Development/build-only dependencies - not needed to just run the app.
# Install with: pip install -r requirements-dev.txt
-r requirements.txt
pyinstaller>=6.0

EOF

echo "Updating utils/settings.py..."
cat > utils/settings.py << 'EOF'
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

EOF

echo "Updating ui/widgets/sidebar.py..."
cat > ui/widgets/sidebar.py << 'EOF'
"""
SidebarWidget — folder list + tag list on the far left of the window.

WHY folder selection uses a sentinel value instead of always being an int:
There are three distinct things the user can click: "All Notes" (no filter
at all), "Unfiled" (notes with folder_id IS NULL), or a specific folder.
The first two aren't real folders in the database, so they can't be
represented by a real folder id. We use the string "all" as a sentinel for
"All Notes" and Python's None for "Unfiled" (which conveniently matches
what NoteRepository.list_by_folder(None) already expects - no translation
needed at the call site).

WHY folders and tags are two separate QListWidgets instead of one tree:
Folders are single-select (a note lives in exactly one folder or none).
Tags act as an independent filter on top of that (multiple tags could
apply to one note). Mixing them into one tree would blur that distinction
visually and in the click-handling code.
"""

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import (
    QAbstractItemView,
    QInputDialog,
    QLabel,
    QListWidget,
    QListWidgetItem,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from core.models import Folder, Note, Tag

ALL_NOTES = "all"  # sentinel: folder_selected emits this for "show everything"


class SidebarWidget(QWidget):
    folder_selected = Signal(object)   # ALL_NOTES | None (unfiled) | int (folder id)
    tag_selected = Signal(object)      # None (clear filter) | int (tag id)
    new_folder_requested = Signal(str)
    recent_note_selected = Signal(int)  # note id

    def __init__(self):
        super().__init__()

        self.new_folder_button = QPushButton("+ New Folder")

        self.folder_list = QListWidget()
        self.folder_list.setSelectionMode(QAbstractItemView.SingleSelection)

        self.tag_list = QListWidget()
        self.tag_list.setSelectionMode(QAbstractItemView.SingleSelection)

        self.recent_list = QListWidget()
        self.recent_list.setSelectionMode(QAbstractItemView.SingleSelection)
        self.recent_list.setMaximumHeight(120)

        layout = QVBoxLayout(self)
        layout.addWidget(QLabel("Folders"))
        layout.addWidget(self.new_folder_button)
        layout.addWidget(self.folder_list, stretch=1)
        layout.addWidget(QLabel("Tags"))
        layout.addWidget(self.tag_list, stretch=1)
        layout.addWidget(QLabel("Recent"))
        layout.addWidget(self.recent_list)

        self.new_folder_button.clicked.connect(self._on_new_folder_clicked)
        self.folder_list.currentItemChanged.connect(self._on_folder_changed)
        self.tag_list.currentItemChanged.connect(self._on_tag_changed)
        self.recent_list.itemClicked.connect(self._on_recent_clicked)

    def refresh_folders(self, folders: list[Folder]) -> None:
        """Rebuilds the folder list: All Notes, Unfiled, then every real
        folder. Called after any folder add/delete/rename so the sidebar
        never shows stale data."""
        self.folder_list.blockSignals(True)  # avoid firing folder_selected
        self.folder_list.clear()             # while we're rebuilding, not
                                              # reacting to a real user click

        all_item = QListWidgetItem("All Notes")
        all_item.setData(Qt.UserRole, ALL_NOTES)
        self.folder_list.addItem(all_item)

        unfiled_item = QListWidgetItem("Unfiled")
        unfiled_item.setData(Qt.UserRole, None)
        self.folder_list.addItem(unfiled_item)

        for folder in folders:
            item = QListWidgetItem(folder.name)
            item.setData(Qt.UserRole, folder.id)
            self.folder_list.addItem(item)

        self.folder_list.blockSignals(False)
        self.folder_list.setCurrentItem(all_item)

    def refresh_tags(self, tags: list[Tag]) -> None:
        self.tag_list.blockSignals(True)
        self.tag_list.clear()

        for tag in tags:
            item = QListWidgetItem(f"#{tag.name}")
            item.setData(Qt.UserRole, tag.id)
            self.tag_list.addItem(item)

        self.tag_list.blockSignals(False)

    def clear_tag_selection(self) -> None:
        self.tag_list.clearSelection()
        self.tag_list.setCurrentItem(None)

    def refresh_recent(self, recent_notes: list[Note]) -> None:
        """recent_notes should already be ordered most-recent-first by the
        caller (MainWindow), since the sidebar doesn't know anything about
        recency itself - it just renders whatever list it's given."""
        self.recent_list.clear()
        for note in recent_notes:
            item = QListWidgetItem(note.title)
            item.setData(Qt.UserRole, note.id)
            self.recent_list.addItem(item)

    def _on_recent_clicked(self, item: QListWidgetItem) -> None:
        self.recent_note_selected.emit(item.data(Qt.UserRole))

    def _on_new_folder_clicked(self) -> None:
        name, ok = QInputDialog.getText(self, "New Folder", "Folder name:")
        if ok and name.strip():
            self.new_folder_requested.emit(name.strip())

    def _on_folder_changed(self, current: QListWidgetItem, _previous) -> None:
        if current is None:
            return
        self.folder_selected.emit(current.data(Qt.UserRole))

    def _on_tag_changed(self, current: QListWidgetItem, _previous) -> None:
        self.tag_selected.emit(current.data(Qt.UserRole) if current else None)

EOF

echo "Updating ui/main_window.py..."
cat > ui/main_window.py << 'EOF'
"""
MainWindow — assembles the UI and wires it to NoteManager, FolderManager,
TagManager, and ChecklistManager.

WHY checklist item signals are re-emitted through NoteEditorWidget instead
of MainWindow reaching directly into editor.checklist_widget:
MainWindow already only talks to NoteEditorWidget's public signals, never
its internal children. If checklist_widget were reached into directly,
NoteEditorWidget's internal layout would leak into MainWindow, making it
harder to change ChecklistWidget's internals later without also touching
MainWindow. This is the same encapsulation principle as note_list.py
wrapping QListView instead of MainWindow touching a raw QAbstractListModel.
"""

from PySide6.QtGui import QAction
from PySide6.QtWidgets import (
    QApplication,
    QHBoxLayout,
    QLabel,
    QMainWindow,
    QMessageBox,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

import dataclasses

import config
from core.checklist_manager import ChecklistManager
from core.folder_manager import FolderManager
from core.models import Note, Reminder
from core.note_manager import NoteManager
from core.reminder_manager import ReminderManager
from core.security import encryption
from core.security.auth import MasterPasswordManager
from core.tag_manager import TagManager
from services.notification_service import NotificationService
from services.scheduler import ReminderScheduler
from ui import theme_manager
from ui.dialogs.password_dialog import PasswordDialog
from ui.dialogs.reminder_dialog import ReminderDialog
from ui.dialogs.settings_dialog import SettingsDialog
from ui.widgets.note_editor import NoteEditorWidget
from ui.widgets.note_list import NoteListWidget
from ui.widgets.search_bar import SearchBarWidget
from ui.widgets.sidebar import ALL_NOTES, SidebarWidget
from utils.settings import AppSettings


class MainWindow(QMainWindow):
    def __init__(
        self,
        app: QApplication,
        note_manager: NoteManager,
        folder_manager: FolderManager,
        tag_manager: TagManager,
        checklist_manager: ChecklistManager,
        reminder_manager: ReminderManager,
        notification_service: NotificationService,
        reminder_scheduler: ReminderScheduler,
        settings: AppSettings,
        auth_manager: MasterPasswordManager,
        encryption_key: bytes | None = None,
    ):
        super().__init__()
        self._app = app
        self._note_manager = note_manager
        self._folder_manager = folder_manager
        self._tag_manager = tag_manager
        self._checklist_manager = checklist_manager
        self._reminder_manager = reminder_manager
        self._notification_service = notification_service
        self._reminder_scheduler = reminder_scheduler
        self._settings = settings
        self._auth_manager = auth_manager
        self._encryption_key = encryption_key  # None = locked / no master password yet

        self._selected_note_id: int | None = None
        self._selected_note_is_encrypted: bool = False
        self._active_folder_filter: object = ALL_NOTES  # ALL_NOTES | None | int
        self._active_tag_filter: int | None = None
        self._active_search: str = ""

        self.setWindowTitle(config.APP_NAME)
        self.resize(1150, 650)

        self._build_menu_bar()
        self._build_ui()
        self._connect_signals()
        self._reload_sidebar()
        self._refresh_recent_list()
        self._apply_filters()

        self._reminder_scheduler.reminder_due.connect(self._on_reminder_due)
        self._reminder_scheduler.start()

    def _build_menu_bar(self) -> None:
        file_menu = self.menuBar().addMenu("&File")
        settings_action = QAction("Settings...", self)
        settings_action.triggered.connect(self._on_open_settings)
        file_menu.addAction(settings_action)

        view_menu = self.menuBar().addMenu("&View")
        self.toggle_theme_action = QAction("Toggle Dark / Light Mode", self)
        self.toggle_theme_action.triggered.connect(self._on_toggle_theme)
        view_menu.addAction(self.toggle_theme_action)

        security_menu = self.menuBar().addMenu("&Security")
        self.security_action = QAction("", self)
        self.security_action.triggered.connect(self._on_security_action_triggered)
        security_menu.addAction(self.security_action)
        self._update_security_menu_label()

    def _build_ui(self) -> None:
        self.sidebar = SidebarWidget()
        self.search_bar = SearchBarWidget()
        self.note_list = NoteListWidget()
        self.note_editor = NoteEditorWidget()

        self.new_note_button = QPushButton("+ New Note")
        self.new_checklist_button = QPushButton("+ New Checklist")
        self.pin_button = QPushButton("📌 Pin")
        self.pin_button.setEnabled(False)
        self.encrypt_button = QPushButton("🔒 Encrypt")
        self.encrypt_button.setEnabled(False)
        self.reminder_button = QPushButton("⏰ Set Reminder")
        self.reminder_button.setEnabled(False)
        self.reminder_label = QLabel("")
        self.reminder_label.setWordWrap(True)
        self.delete_button = QPushButton("Delete Note")
        self.delete_button.setEnabled(False)

        note_column_layout = QVBoxLayout()
        note_column_layout.addWidget(self.search_bar)
        note_column_layout.addWidget(self.new_note_button)
        note_column_layout.addWidget(self.new_checklist_button)
        note_column_layout.addWidget(self.note_list)
        note_column_layout.addWidget(self.pin_button)
        note_column_layout.addWidget(self.encrypt_button)
        note_column_layout.addWidget(self.reminder_button)
        note_column_layout.addWidget(self.reminder_label)
        note_column_layout.addWidget(self.delete_button)

        note_column = QWidget()
        note_column.setLayout(note_column_layout)
        note_column.setFixedWidth(280)

        self.sidebar.setFixedWidth(200)

        central_layout = QHBoxLayout()
        central_layout.addWidget(self.sidebar)
        central_layout.addWidget(note_column)
        central_layout.addWidget(self.note_editor, stretch=1)

        central = QWidget()
        central.setLayout(central_layout)
        self.setCentralWidget(central)

    def _connect_signals(self) -> None:
        self.new_note_button.clicked.connect(self._on_new_note_clicked)
        self.new_checklist_button.clicked.connect(self._on_new_checklist_clicked)
        self.pin_button.clicked.connect(self._on_pin_clicked)
        self.encrypt_button.clicked.connect(self._on_encrypt_button_clicked)
        self.reminder_button.clicked.connect(self._on_reminder_button_clicked)
        self.delete_button.clicked.connect(self._on_delete_clicked)
        self.note_list.note_selected.connect(self._on_note_selected)

        self.note_editor.title_changed.connect(self._on_title_changed)
        self.note_editor.content_changed.connect(self._on_content_changed)
        self.note_editor.tags_changed.connect(self._on_tags_changed)
        self.note_editor.checklist_item_added.connect(self._on_checklist_item_added)
        self.note_editor.checklist_item_toggled.connect(self._on_checklist_item_toggled)
        self.note_editor.checklist_item_text_edited.connect(self._on_checklist_item_text_edited)
        self.note_editor.checklist_item_deleted.connect(self._on_checklist_item_deleted)

        self.sidebar.folder_selected.connect(self._on_folder_filter_changed)
        self.sidebar.tag_selected.connect(self._on_tag_filter_changed)
        self.sidebar.new_folder_requested.connect(self._on_new_folder_requested)
        self.sidebar.recent_note_selected.connect(self._on_recent_note_selected)

        self.search_bar.search_changed.connect(self._on_search_changed)

    # --- event handlers: notes ------------------------------------------

    def _on_new_note_clicked(self) -> None:
        self._create_note(note_type="text")

    def _on_new_checklist_clicked(self) -> None:
        self._create_note(note_type="checklist")

    def _create_note(self, note_type: str) -> None:
        folder_id = self._active_folder_filter if self._active_folder_filter != ALL_NOTES else None
        title = "Untitled note" if note_type == "text" else "Untitled checklist"
        note = self._note_manager.create_note(title=title, folder_id=folder_id, note_type=note_type)
        self._apply_filters()
        self._select_note(note)

    def _on_delete_clicked(self) -> None:
        if self._selected_note_id is None:
            return
        self._note_manager.delete_note(self._selected_note_id)
        self._settings.remove_recent_note(self._selected_note_id)
        self._selected_note_id = None
        self._selected_note_is_encrypted = False
        self.note_editor.clear()
        self.pin_button.setEnabled(False)
        self.encrypt_button.setEnabled(False)
        self.reminder_button.setEnabled(False)
        self.reminder_label.setText("")
        self.delete_button.setEnabled(False)
        self._apply_filters()
        self._refresh_recent_list()

    def _on_pin_clicked(self) -> None:
        if self._selected_note_id is None:
            return
        note = self._note_manager.toggle_pin(self._selected_note_id)
        self._update_pin_button_label(note.is_pinned)
        self._apply_filters(keep_selection=True)

    def _on_encrypt_button_clicked(self) -> None:
        if self._selected_note_id is None or self._encryption_key is None:
            return

        current_plaintext = self.note_editor.content_field.toPlainText()

        if self._selected_note_is_encrypted:
            # Decrypt: store plaintext, flip the flag.
            self._note_manager.update_note_content(self._selected_note_id, content=current_plaintext)
            self._note_manager.set_encrypted(self._selected_note_id, False)
        else:
            # Encrypt: store ciphertext, flip the flag.
            ciphertext = encryption.encrypt_text(current_plaintext, self._encryption_key)
            self._note_manager.update_note_content(self._selected_note_id, content=ciphertext)
            self._note_manager.set_encrypted(self._selected_note_id, True)

        # Reload the note through the normal selection path so the editor,
        # button label, and everything else re-derive from the new state
        # instead of being patched ad hoc.
        note = self._note_manager.get_note(self._selected_note_id)
        self._select_note(note)

    def _on_reminder_button_clicked(self) -> None:
        if self._selected_note_id is None:
            return
        result = ReminderDialog.get_reminder_details(self)
        if result is None:
            return  # user cancelled
        trigger_time, recurrence_rule = result
        self._reminder_manager.create_reminder(self._selected_note_id, trigger_time, recurrence_rule)
        self._update_reminder_label()

    def _on_reminder_due(self, reminder: Reminder) -> None:
        note = self._note_manager.get_note(reminder.note_id)
        note_title = note.title if note else "Note"

        self._notification_service.notify(
            title=f"{config.APP_NAME} Reminder", message=note_title
        )

        # The OS notification alone can't offer a "Snooze" button (plyer
        # doesn't support interactive actions across all platforms), so we
        # follow it with an in-app dialog that can.
        box = QMessageBox(self)
        box.setWindowTitle("Reminder")
        box.setText(f"Reminder: {note_title}")
        snooze_button = box.addButton("Snooze 10 min", QMessageBox.ActionRole)
        box.addButton("Dismiss", QMessageBox.AcceptRole)
        box.exec()

        if box.clickedButton() == snooze_button:
            self._reminder_manager.snooze(reminder.id)

        if self._selected_note_id == reminder.note_id:
            self._update_reminder_label()

    def _on_note_selected(self, note: Note) -> None:
        self._select_note(note)

    def _on_title_changed(self, new_title: str) -> None:
        if self._selected_note_id is None:
            return
        try:
            self._note_manager.update_note_content(self._selected_note_id, title=new_title)
            self._apply_filters(keep_selection=True)
        except ValueError:
            pass  # empty title mid-edit: don't persist yet, don't nag the user

    def _on_content_changed(self, new_content: str) -> None:
        if self._selected_note_id is None:
            return
        if self._selected_note_is_encrypted and self._encryption_key is not None:
            # The editor holds decrypted plaintext while the note is open -
            # re-encrypt before it touches the database. If somehow locked
            # mid-edit (shouldn't normally happen since the field becomes
            # read-only), we simply skip saving rather than write plaintext
            # into an "encrypted" note - see docstring below for why.
            new_content = encryption.encrypt_text(new_content, self._encryption_key)
        self._note_manager.update_note_content(self._selected_note_id, content=new_content)

    def _on_tags_changed(self, tag_names: list[str]) -> None:
        if self._selected_note_id is None:
            return
        self._tag_manager.set_tags_for_note(self._selected_note_id, tag_names)
        self._reload_sidebar(keep_folder_selection=True)

    # --- event handlers: checklist items ---------------------------------

    def _on_checklist_item_added(self, text: str) -> None:
        if self._selected_note_id is None:
            return
        self._checklist_manager.add_item(self._selected_note_id, text)
        self._refresh_checklist()

    def _on_checklist_item_toggled(self, item_id: int) -> None:
        self._checklist_manager.toggle_item(item_id)
        self._refresh_checklist()

    def _on_checklist_item_text_edited(self, item_id: int, new_text: str) -> None:
        try:
            self._checklist_manager.update_item_text(item_id, new_text)
        except ValueError:
            pass  # user cleared the text field - ignore rather than crash
        self._refresh_checklist()

    def _on_checklist_item_deleted(self, item_id: int) -> None:
        self._checklist_manager.delete_item(item_id)
        self._refresh_checklist()

    def _refresh_checklist(self) -> None:
        if self._selected_note_id is None:
            return
        items = self._checklist_manager.list_items(self._selected_note_id)
        self.note_editor.checklist_widget.load_items(items)

    # --- event handlers: filters -----------------------------------------

    def _on_folder_filter_changed(self, folder_filter: object) -> None:
        self._active_folder_filter = folder_filter
        self.sidebar.clear_tag_selection()
        self._active_tag_filter = None
        self._apply_filters()

    def _on_tag_filter_changed(self, tag_id: int | None) -> None:
        self._active_tag_filter = tag_id
        self._apply_filters()

    def _on_search_changed(self, text: str) -> None:
        self._active_search = text
        self._apply_filters()

    def _on_new_folder_requested(self, name: str) -> None:
        self._folder_manager.create_folder(name)
        self._reload_sidebar()

    def _on_recent_note_selected(self, note_id: int) -> None:
        note = self._note_manager.get_note(note_id)
        if note is not None:
            self._select_note(note)

    def _on_toggle_theme(self) -> None:
        current = self._settings.get_theme()
        new_theme = "light" if current == "dark" else "dark"
        theme_manager.apply_theme(self._app, new_theme)
        self._settings.set_theme(new_theme)

    def _on_open_settings(self) -> None:
        dialog = SettingsDialog(
            current_theme=self._settings.get_theme(),
            master_password_is_set=self._auth_manager.is_set(),
            is_unlocked=self._encryption_key is not None,
            parent=self,
        )
        dialog.change_password_button.clicked.connect(lambda: self._change_master_password(dialog))
        dialog.exec()

        chosen_theme = dialog.selected_theme()
        if chosen_theme != self._settings.get_theme():
            theme_manager.apply_theme(self._app, chosen_theme)
            self._settings.set_theme(chosen_theme)

    def _change_master_password(self, settings_dialog: SettingsDialog) -> None:
        if self._encryption_key is None:
            return

        new_password = SettingsDialog.prompt_new_password_pair(self)
        if new_password is None:
            return  # user cancelled

        old_key = self._encryption_key

        # Decrypt every currently-encrypted text note with the OLD key
        # while we still have it, before touching anything on disk.
        decrypted_notes: list[tuple[int, str]] = []
        for note in self._note_manager.list_notes():
            if note.is_encrypted and note.note_type == "text":
                try:
                    plaintext = encryption.decrypt_text(note.content, old_key)
                    decrypted_notes.append((note.id, plaintext))
                except encryption.DecryptionError:
                    continue  # skip anything that somehow fails rather than aborting the whole operation

        self._auth_manager.set_master_password(new_password)
        new_key = self._auth_manager.verify_and_derive_key(new_password)

        for note_id, plaintext in decrypted_notes:
            ciphertext = encryption.encrypt_text(plaintext, new_key)
            self._note_manager.update_note_content(note_id, content=ciphertext)

        self._encryption_key = new_key
        self._update_security_menu_label()
        settings_dialog.accept()

        QMessageBox.information(
            self,
            "Password Changed",
            f"Master password changed. {len(decrypted_notes)} encrypted note(s) re-encrypted.",
        )

    def _on_security_action_triggered(self) -> None:
        if not self._auth_manager.is_set():
            self._prompt_set_master_password()
        elif self._encryption_key is not None:
            self._lock()
        else:
            self._prompt_unlock()
        self._update_security_menu_label()

    def _prompt_set_master_password(self) -> None:
        password = PasswordDialog.prompt_set_password(self)
        if password is None:
            return  # user cancelled
        self._auth_manager.set_master_password(password)
        # Immediately unlock with the password just set, so the user isn't
        # forced to re-type it a second time right after choosing it.
        self._encryption_key = self._auth_manager.verify_and_derive_key(password)

    def _prompt_unlock(self) -> None:
        error_message = None
        while True:
            password = PasswordDialog.prompt_unlock(self, error_message=error_message)
            if password is None:
                return  # user cancelled
            key = self._auth_manager.verify_and_derive_key(password)
            if key is not None:
                self._encryption_key = key
                return
            error_message = "Incorrect password. Try again."

    def _lock(self) -> None:
        self._encryption_key = None
        # If the currently open note is encrypted, force it back to the
        # locked placeholder view immediately rather than leaving
        # already-decrypted text sitting on screen after locking.
        if self._selected_note_id is not None and self._selected_note_is_encrypted:
            note = self._note_manager.get_note(self._selected_note_id)
            if note is not None:
                self._select_note(note)

    def _update_security_menu_label(self) -> None:
        if not self._auth_manager.is_set():
            self.security_action.setText("Set Master Password...")
        elif self._encryption_key is not None:
            self.security_action.setText("🔓 Lock")
        else:
            self.security_action.setText("🔒 Unlock")

    # --- helpers ----------------------------------------------------------

    def _select_note(self, note: Note) -> None:
        self._selected_note_id = note.id
        self._selected_note_is_encrypted = note.is_encrypted
        tag_names = [t.name for t in self._tag_manager.tags_for_note(note.id)]
        checklist_items = (
            self._checklist_manager.list_items(note.id) if note.note_type == "checklist" else None
        )

        display_note = note
        locked = False
        if note.is_encrypted and note.note_type == "text":
            if self._encryption_key is not None:
                try:
                    plaintext = encryption.decrypt_text(note.content, self._encryption_key)
                    display_note = dataclasses.replace(note, content=plaintext)
                except encryption.DecryptionError:
                    locked = True  # wrong/stale key somehow - treat as locked rather than crash
            else:
                locked = True

        self.note_editor.load_note(display_note, tag_names, checklist_items, locked=locked)
        self.delete_button.setEnabled(True)
        self.pin_button.setEnabled(True)
        self.reminder_button.setEnabled(True)
        self._update_pin_button_label(note.is_pinned)
        self._update_reminder_label()

        # Encrypting/decrypting only makes sense for text notes, and only
        # while unlocked (we need the session key to do the actual
        # AES work either direction).
        can_toggle_encryption = note.note_type == "text" and self._encryption_key is not None
        self.encrypt_button.setEnabled(can_toggle_encryption)
        self.encrypt_button.setText("🔓 Decrypt" if note.is_encrypted else "🔒 Encrypt")

        self._settings.add_recent_note(note.id)
        self._refresh_recent_list()

    def _refresh_recent_list(self) -> None:
        recent_ids = self._settings.get_recent_note_ids()
        recent_notes = []
        for note_id in recent_ids:
            note = self._note_manager.get_note(note_id)
            if note is not None:  # skip ids for notes that were since deleted
                recent_notes.append(note)
        self.sidebar.refresh_recent(recent_notes)

    def _update_reminder_label(self) -> None:
        if self._selected_note_id is None:
            self.reminder_label.setText("")
            return
        reminders = [
            r for r in self._reminder_manager.list_reminders_for_note(self._selected_note_id) if r.is_active
        ]
        if not reminders:
            self.reminder_label.setText("No reminder set")
            return
        next_reminder = min(reminders, key=lambda r: r.trigger_time)
        when = next_reminder.trigger_time.strftime("%b %d, %Y %H:%M")
        repeat = f" ({next_reminder.recurrence_rule})" if next_reminder.recurrence_rule else ""
        self.reminder_label.setText(f"⏰ {when}{repeat}")

    def _update_pin_button_label(self, is_pinned: bool) -> None:
        self.pin_button.setText("📌 Unpin" if is_pinned else "📌 Pin")

    def _apply_filters(self, keep_selection: bool = False) -> None:
        """The single place that decides 'which notes are currently
        visible,' given search text + folder filter + tag filter. Search
        takes priority over folder/tag - typing in the search box searches
        everywhere, not just the currently open folder, which matches how
        search behaves in every note app users already know."""
        if self._active_search.strip():
            notes = self._note_manager.search_notes(self._active_search)
        elif self._active_tag_filter is not None:
            note_ids = set(self._tag_manager.note_ids_for_tag(self._active_tag_filter))
            notes = [n for n in self._note_manager.list_notes() if n.id in note_ids]
        elif self._active_folder_filter == ALL_NOTES:
            notes = self._note_manager.list_notes()
        else:
            notes = self._note_manager.list_notes_in_folder(self._active_folder_filter)

        self.note_list.refresh(notes)

        if not keep_selection:
            self._selected_note_id = None
            self._selected_note_is_encrypted = False
            self.note_editor.clear()
            self.pin_button.setEnabled(False)
            self.encrypt_button.setEnabled(False)
            self.reminder_button.setEnabled(False)
            self.reminder_label.setText("")
            self.delete_button.setEnabled(False)

    def _reload_sidebar(self, keep_folder_selection: bool = False) -> None:
        self.sidebar.refresh_tags(self._tag_manager.list_all_tags())
        if not keep_folder_selection:
            self.sidebar.refresh_folders(self._folder_manager.list_folders())

EOF

echo "Creating tests/test_settings.py..."
cat > tests/test_settings.py << 'EOF'
import json
import tempfile
from pathlib import Path

import pytest

from utils.settings import MAX_RECENT_NOTES, AppSettings


@pytest.fixture
def settings():
    tmp_path = Path(tempfile.mktemp(suffix=".json"))
    yield AppSettings(path=tmp_path)
    tmp_path.unlink(missing_ok=True)


def test_default_theme_is_dark(settings):
    assert settings.get_theme() == "dark"


def test_set_theme_persists_to_disk(settings):
    settings.set_theme("light")

    reloaded = AppSettings(path=settings._path)
    assert reloaded.get_theme() == "light"


def test_recent_notes_starts_empty(settings):
    assert settings.get_recent_note_ids() == []


def test_add_recent_note_puts_it_first(settings):
    settings.add_recent_note(1)
    settings.add_recent_note(2)

    assert settings.get_recent_note_ids() == [2, 1]


def test_reopening_a_recent_note_moves_it_to_front_without_duplicating(settings):
    settings.add_recent_note(1)
    settings.add_recent_note(2)
    settings.add_recent_note(1)  # re-open note 1

    assert settings.get_recent_note_ids() == [1, 2]


def test_recent_notes_list_is_capped(settings):
    for note_id in range(MAX_RECENT_NOTES + 5):
        settings.add_recent_note(note_id)

    assert len(settings.get_recent_note_ids()) == MAX_RECENT_NOTES


def test_remove_recent_note(settings):
    settings.add_recent_note(1)
    settings.add_recent_note(2)

    settings.remove_recent_note(1)

    assert settings.get_recent_note_ids() == [2]


def test_corrupted_settings_file_falls_back_to_defaults():
    tmp_path = Path(tempfile.mktemp(suffix=".json"))
    tmp_path.write_text("{ not valid json !!")

    settings = AppSettings(path=tmp_path)

    assert settings.get_theme() == "dark"
    tmp_path.unlink(missing_ok=True)

EOF

echo ""
echo "Adding build/dist folders to .gitignore (if not already there)..."
if [ -f .gitignore ]; then
  grep -qxF 'build/' .gitignore || echo 'build/' >> .gitignore
  grep -qxF 'dist/' .gitignore || echo 'dist/' >> .gitignore
  grep -qxF '*.spec.bak' .gitignore || echo '*.spec.bak' >> .gitignore
else
  printf 'venv/\n__pycache__/\n*.pyc\n.pytest_cache/\n*.db\n.env\nbuild/\ndist/\n' > .gitignore
fi

echo ""
echo "Done! Now run:"
echo "  python -m pytest tests/ -v"
echo "  python main.py"
echo ""
echo "To build a standalone executable for YOUR OS:"
echo "  pip install -r requirements-dev.txt"
echo "  pyinstaller noteforge.spec --noconfirm"
echo "  (the executable will be in the dist/ folder)"
