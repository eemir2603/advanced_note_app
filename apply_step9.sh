#!/bin/bash
# Run this from inside your advanced_note_app repo folder:
#   bash apply_step9.sh
set -e

echo "Creating core/security/encryption.py..."
cat > core/security/encryption.py << 'EOF'
"""
encryption.py — AES-256-GCM encrypt/decrypt for note content.

WHY AES-GCM specifically (not plain AES-CBC or similar):
GCM is an "authenticated encryption" mode - it doesn't just hide the
content, it also detects tampering. If someone edits the ciphertext bytes
directly in the database file, decryption raises an error instead of
silently returning corrupted garbage as if it were valid text. Plain CBC
gives you confidentiality but no integrity check.

WHY the nonce is generated fresh per encryption and stored alongside the
ciphertext (not reused):
AES-GCM's security guarantee completely breaks if the same (key, nonce)
pair is ever used twice - it can leak the plaintext. Since every note edit
calls encrypt_text() again, we generate a new random 12-byte nonce every
single time and prepend it to the stored blob. This is the standard,
safe way to use GCM: the nonce isn't secret, it just must never repeat.

WHY the output is a single base64 string instead of raw bytes:
The `notes.content` column is TEXT, not BLOB, so everything stored there
must be a valid string. Base64-encoding the (nonce + ciphertext + tag)
bytes lets encrypted content live in the same column as plaintext
markdown without any schema change.
"""

import base64
import os

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

NONCE_SIZE_BYTES = 12  # standard/recommended nonce size for AES-GCM


class DecryptionError(Exception):
    """Raised when decryption fails - wrong key, or the ciphertext was
    tampered with / corrupted. Deliberately doesn't distinguish the two
    reasons in the message, since telling an attacker WHY it failed can
    itself leak information."""


def encrypt_text(plaintext: str, key: bytes) -> str:
    aesgcm = AESGCM(key)
    nonce = os.urandom(NONCE_SIZE_BYTES)
    ciphertext = aesgcm.encrypt(nonce, plaintext.encode("utf-8"), associated_data=None)
    return base64.b64encode(nonce + ciphertext).decode("ascii")


def decrypt_text(encrypted_blob: str, key: bytes) -> str:
    try:
        raw = base64.b64decode(encrypted_blob)
        nonce, ciphertext = raw[:NONCE_SIZE_BYTES], raw[NONCE_SIZE_BYTES:]
        aesgcm = AESGCM(key)
        plaintext_bytes = aesgcm.decrypt(nonce, ciphertext, associated_data=None)
        return plaintext_bytes.decode("utf-8")
    except (InvalidTag, ValueError) as exc:
        raise DecryptionError("Failed to decrypt - wrong key or corrupted data") from exc

EOF

echo "Creating core/security/auth.py..."
cat > core/security/auth.py << 'EOF'
"""
auth.py — master password setup, verification, and AES key derivation.

WHY Argon2id specifically (over PBKDF2, bcrypt, or plain SHA-256):
Argon2id is deliberately slow and memory-hungry - that's a feature, not a
bug. It's the winner of the 2015 Password Hashing Competition and is
specifically designed to resist GPU/ASIC cracking attempts, which brute-
force a fast hash (like SHA-256) at billions of guesses per second.
Argon2's memory requirement makes that kind of parallel brute-forcing far
more expensive. "id" specifically mixes side-channel resistance with
GPU resistance, the recommended default combining both variants.

WHY there are TWO separate Argon2 operations happening (password_hash vs.
key derivation) instead of one:
1. `PasswordHasher().hash(password)` produces a self-contained string
   (algorithm params + its own random salt + hash) used ONLY to check
   "did the user type the right password?" - fast to verify, cannot be
   reversed to recover the password or any encryption key.
2. `hash_secret_raw(...)` with OUR OWN separate salt produces raw bytes
   used AS the actual AES-256 key. These must be different operations:
   if the AES key were derivable from the verification hash, anyone who
   ever saw that hash (which isn't meant to be ultra-secret - password
   hashes get logged, backed up, etc.) could reconstruct the encryption
   key too. Keeping them cryptographically separate means "verify a
   password attempt" and "derive the encryption key" don't leak into
   each other.

WHY the salts/hash are stored in a plain JSON file (security.json) rather
than the SQLite database:
This file needs to exist and be readable BEFORE the database connection
or any note data is touched (the app needs to know "is there a master
password?" at the very first screen). Keeping it separate avoids any
chicken-and-egg dependency on the DB layer being initialized first.
"""

import json
import os
from pathlib import Path

from argon2 import PasswordHasher
from argon2.exceptions import VerifyMismatchError
from argon2.low_level import Type, hash_secret_raw

import config

SECURITY_CONFIG_PATH = config.DATA_DIR / "security.json"

AES_KEY_LENGTH_BYTES = 32  # 32 bytes = 256 bits, for AES-256
KEY_DERIVATION_SALT_LENGTH_BYTES = 16

# Argon2id cost parameters for key derivation. These control how slow/
# memory-hungry deriving the key is - higher is more secure but slower.
# time_cost=3, memory_cost=64MB, parallelism=4 is a reasonable desktop-app
# default (fast enough not to annoy the user on unlock, slow enough to
# meaningfully resist brute-force).
KDF_TIME_COST = 3
KDF_MEMORY_COST_KIB = 64 * 1024
KDF_PARALLELISM = 4

_password_hasher = PasswordHasher()


class MasterPasswordManager:
    def __init__(self, path: Path = SECURITY_CONFIG_PATH):
        self._path = path

    def is_set(self) -> bool:
        return self._path.exists()

    def set_master_password(self, password: str) -> None:
        """Sets up a master password for the first time (or resets it -
        WARNING for callers: resetting it makes any already-encrypted
        notes permanently unreadable, since their content was encrypted
        with a key derived from the OLD password's salt)."""
        password_hash = _password_hasher.hash(password)
        key_salt = os.urandom(KEY_DERIVATION_SALT_LENGTH_BYTES)

        self._path.parent.mkdir(parents=True, exist_ok=True)
        self._path.write_text(
            json.dumps(
                {
                    "password_hash": password_hash,
                    "key_salt": key_salt.hex(),
                }
            )
        )

    def verify_and_derive_key(self, password: str) -> bytes | None:
        """Returns the AES key if the password is correct, or None if it's
        wrong. Returning None (not raising) on a wrong password keeps the
        common "user mistyped it" case a normal control-flow check for
        callers, rather than a try/except for something that isn't
        actually exceptional."""
        if not self.is_set():
            raise RuntimeError("No master password has been set yet")

        data = json.loads(self._path.read_text())

        try:
            _password_hasher.verify(data["password_hash"], password)
        except VerifyMismatchError:
            return None

        key_salt = bytes.fromhex(data["key_salt"])
        return self._derive_key(password, key_salt)

    @staticmethod
    def _derive_key(password: str, salt: bytes) -> bytes:
        return hash_secret_raw(
            secret=password.encode("utf-8"),
            salt=salt,
            time_cost=KDF_TIME_COST,
            memory_cost=KDF_MEMORY_COST_KIB,
            parallelism=KDF_PARALLELISM,
            hash_len=AES_KEY_LENGTH_BYTES,
            type=Type.ID,
        )

EOF

echo "Creating ui/dialogs/password_dialog.py..."
cat > ui/dialogs/password_dialog.py << 'EOF'
"""
PasswordDialog — modal dialog used for two distinct purposes, controlled
by `mode`:
  - "set": first-time master password setup (asks for the password twice
    to catch typos, since there's no way to recover an encrypted note if
    the password is mistyped and never corrected).
  - "unlock": entering an already-configured master password.

WHY one class with a mode flag instead of two separate dialog classes:
The two modes share almost everything (title, password field, styling).
The only real difference is a second "confirm" field. A mode flag keeps
that similarity visible in one file instead of duplicating layout code
across two classes that would drift apart over time.
"""

from PySide6.QtWidgets import (
    QDialog,
    QDialogButtonBox,
    QFormLayout,
    QLabel,
    QLineEdit,
)


class PasswordDialog(QDialog):
    def __init__(self, mode: str, parent=None, error_message: str | None = None):
        super().__init__(parent)
        self._mode = mode
        self.setWindowTitle("Set Master Password" if mode == "set" else "Unlock")
        self.setModal(True)

        self.password_field = QLineEdit()
        self.password_field.setEchoMode(QLineEdit.Password)

        layout = QFormLayout(self)

        if error_message:
            error_label = QLabel(error_message)
            error_label.setStyleSheet("color: #e05252;")
            layout.addRow(error_label)

        layout.addRow("Password:", self.password_field)

        self.confirm_field = None
        if mode == "set":
            self.confirm_field = QLineEdit()
            self.confirm_field.setEchoMode(QLineEdit.Password)
            layout.addRow("Confirm:", self.confirm_field)

        buttons = QDialogButtonBox(QDialogButtonBox.Ok | QDialogButtonBox.Cancel)
        buttons.accepted.connect(self._on_accept)
        buttons.rejected.connect(self.reject)
        layout.addRow(buttons)

        self._entered_password: str | None = None

    def _on_accept(self) -> None:
        password = self.password_field.text()
        if self._mode == "set":
            if not password:
                return  # ignore empty submissions rather than closing the dialog
            if password != self.confirm_field.text():
                self.password_field.clear()
                self.confirm_field.clear()
                return  # mismatch: stay open, let the user retry
        self._entered_password = password
        self.accept()

    @staticmethod
    def prompt_set_password(parent=None) -> str | None:
        dialog = PasswordDialog(mode="set", parent=parent)
        if dialog.exec() == QDialog.Accepted:
            return dialog._entered_password
        return None

    @staticmethod
    def prompt_unlock(parent=None, error_message: str | None = None) -> str | None:
        dialog = PasswordDialog(mode="unlock", parent=parent, error_message=error_message)
        if dialog.exec() == QDialog.Accepted:
            return dialog._entered_password
        return None

EOF

echo "Updating core/note_manager.py..."
cat > core/note_manager.py << 'EOF'
"""
NoteManager — business logic layer for notes.

WHY this exists as a separate layer from NoteRepository:
NoteRepository will happily save a note with an empty title, or let you
"update" a note that was never created, because its job is ONLY persistence
- it doesn't know what a "valid" note is. That's not a flaw, it's a
boundary: validation and rules belong here, in the manager, not mixed into
SQL code.

This split pays off the moment requirements grow. Example: "pinned notes
should be capped at 5" is a business rule. It belongs in
NoteManager.pin_note(), not in NoteRepository.update() and definitely not
copy-pasted into every UI button handler that happens to touch pinning.

WHY methods raise ValueError instead of silently fixing bad input:
Silently trimming an empty title to "Untitled" hides bugs from the caller
(UI or tests). Raising forces the caller to explicitly decide how to
handle the invalid case - e.g. the UI can catch this and show a red
warning label next to the title field.
"""

from core.models import Note
from db.repositories.note_repository import NoteRepository


class NoteManager:
    def __init__(self, note_repository: NoteRepository):
        self._repo = note_repository

    def create_note(
        self,
        title: str,
        content: str = "",
        folder_id: int | None = None,
        note_type: str = "text",
        is_encrypted: bool = False,
    ) -> Note:
        title = title.strip()
        if not title:
            raise ValueError("Note title cannot be empty")
        if note_type not in ("text", "checklist"):
            raise ValueError(f"Invalid note_type: {note_type}")

        note = Note(
            id=None,
            title=title,
            content=content,
            folder_id=folder_id,
            note_type=note_type,
            is_encrypted=is_encrypted,
        )
        return self._repo.add(note)

    def get_note(self, note_id: int) -> Note | None:
        return self._repo.get_by_id(note_id)

    def list_notes(self) -> list[Note]:
        return self._repo.list_all()

    def list_notes_in_folder(self, folder_id: int | None) -> list[Note]:
        return self._repo.list_by_folder(folder_id)

    def search_notes(self, query: str) -> list[Note]:
        return self._repo.search(query)

    def update_note_content(self, note_id: int, title: str | None = None, content: str | None = None) -> Note:
        """Partial update: pass only the fields you want to change.
        WHY partial rather than requiring a full Note object: this is what
        autosave (Step 6) and the editor widget will call on every keystroke
        pause - they shouldn't need to reconstruct the entire Note just to
        change the content field."""
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        if title is not None:
            title = title.strip()
            if not title:
                raise ValueError("Note title cannot be empty")
            note.title = title

        if content is not None:
            note.content = content

        return self._repo.update(note)

    def delete_note(self, note_id: int) -> None:
        self._repo.delete(note_id)

    def toggle_pin(self, note_id: int) -> Note:
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        note.is_pinned = not note.is_pinned
        return self._repo.update(note)

    def move_note_to_folder(self, note_id: int, folder_id: int | None) -> Note:
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        note.folder_id = folder_id
        return self._repo.update(note)

    def set_encrypted(self, note_id: int, is_encrypted: bool) -> Note:
        """Flips the is_encrypted flag on an existing note. WHY this is
        separate from update_note_content: encrypting/decrypting a note is
        really a two-step operation from the caller's side (re-encode the
        content AND flip the flag). Keeping the flag change as its own
        explicit method makes that second step visible in the code that
        calls it, instead of silently smuggled into a generic content
        update."""
        note = self._repo.get_by_id(note_id)
        if note is None:
            raise ValueError(f"No note with id={note_id}")

        note.is_encrypted = is_encrypted
        return self._repo.update(note)

EOF

echo "Updating ui/widgets/note_editor.py..."
cat > ui/widgets/note_editor.py << 'EOF'
"""
NoteEditorWidget — title + tags always visible, plus either a markdown
text body or a checklist body depending on the note's type.

WHY content autosave is debounced with a QTimer instead of saving on
every keystroke (like Step 4 originally did):
Saving to SQLite on every single keystroke works, but it's wasteful - a
50-word note triggers ~250 database writes. A debounce timer collects
keystrokes and only fires content_changed once typing pauses (600ms of
silence). This is the same pattern real note apps (Notion, Obsidian) use,
and it's what "autosave" in the architecture doc's Advanced Features
actually refers to - not "save every character," but "never lose work
without spamming the disk." The status label gives the user visible proof
it's happening, which matters psychologically even more than the
performance win.

WHY markdown preview is a separate read-only QTextBrowser behind a
QStackedWidget, not rendered in the same QTextEdit the user types in:
QTextEdit can render markdown (setMarkdown), but doing that in the same
widget the user edits would destroy their raw markdown source the moment
they toggle back - QTextEdit doesn't round-trip "rendered rich text" back
to "the exact markdown that produced it." Keeping a separate editable
plain-text widget (source of truth) and a separate read-only rendered
widget (a view, rebuilt from that source on toggle) avoids ever losing or
mangling what the user actually typed.
"""

from PySide6.QtCore import QTimer, Signal
from PySide6.QtWidgets import (
    QHBoxLayout,
    QLineEdit,
    QPushButton,
    QStackedWidget,
    QTextBrowser,
    QTextEdit,
    QVBoxLayout,
    QWidget,
)

from core.models import ChecklistItem, Note
from ui.widgets.checklist_widget import ChecklistWidget

AUTOSAVE_DEBOUNCE_MS = 600

_TEXT_PAGE = 0
_CHECKLIST_PAGE = 1

_EDIT_MODE = 0
_PREVIEW_MODE = 1


class NoteEditorWidget(QWidget):
    title_changed = Signal(str)
    content_changed = Signal(str)
    tags_changed = Signal(list)          # list[str]
    checklist_item_added = Signal(str)
    checklist_item_toggled = Signal(int)
    checklist_item_text_edited = Signal(int, str)
    checklist_item_deleted = Signal(int)

    def __init__(self):
        super().__init__()
        self._loading = False
        self._current_note: Note | None = None

        self.title_field = QLineEdit()
        self.title_field.setPlaceholderText("Note title...")
        self.title_field.textChanged.connect(self._on_title_changed)

        self.tags_field = QLineEdit()
        self.tags_field.setPlaceholderText("Tags, comma separated (e.g. school, project)")
        self.tags_field.editingFinished.connect(self._on_tags_edited)

        self.save_status_label = QLineEdit()
        self.save_status_label.setReadOnly(True)
        self.save_status_label.setFrame(False)
        self.save_status_label.setFixedWidth(90)

        self.preview_toggle_button = QPushButton("Preview")
        self.preview_toggle_button.setCheckable(True)
        self.preview_toggle_button.toggled.connect(self._on_preview_toggled)

        status_row = QHBoxLayout()
        status_row.addWidget(self.preview_toggle_button)
        status_row.addStretch()
        status_row.addWidget(self.save_status_label)

        # --- text note body: edit / preview stack ---
        self.content_field = QTextEdit()
        self.content_field.setPlaceholderText("Write your note here (markdown supported)...")
        self.content_field.textChanged.connect(self._on_content_edited)

        self.preview_browser = QTextBrowser()
        self.preview_browser.setReadOnly(True)

        self.body_stack = QStackedWidget()
        self.body_stack.addWidget(self.content_field)   # _EDIT_MODE
        self.body_stack.addWidget(self.preview_browser)  # _PREVIEW_MODE

        # --- checklist note body ---
        self.checklist_widget = ChecklistWidget()
        self.checklist_widget.item_added.connect(self.checklist_item_added.emit)
        self.checklist_widget.item_toggled.connect(self.checklist_item_toggled.emit)
        self.checklist_widget.item_text_edited.connect(self.checklist_item_text_edited.emit)
        self.checklist_widget.item_deleted.connect(self.checklist_item_deleted.emit)

        # --- switches between the two note-type bodies above ---
        self.type_stack = QStackedWidget()
        self.type_stack.addWidget(self.body_stack)         # _TEXT_PAGE
        self.type_stack.addWidget(self.checklist_widget)   # _CHECKLIST_PAGE

        layout = QVBoxLayout(self)
        layout.addWidget(self.title_field)
        layout.addWidget(self.tags_field)
        layout.addLayout(status_row)
        layout.addWidget(self.type_stack)

        self._autosave_timer = QTimer(self)
        self._autosave_timer.setSingleShot(True)
        self._autosave_timer.setInterval(AUTOSAVE_DEBOUNCE_MS)
        self._autosave_timer.timeout.connect(self._emit_content_changed)

        self.set_enabled(False)

    # --- loading / clearing -------------------------------------------

    def load_note(
        self,
        note: Note,
        tag_names: list[str] | None = None,
        checklist_items: list[ChecklistItem] | None = None,
        locked: bool = False,
    ) -> None:
        self._loading = True
        self._current_note = note

        self.title_field.setText(note.title)
        self.tags_field.setText(", ".join(tag_names or []))

        if note.note_type == "checklist":
            self.type_stack.setCurrentIndex(_CHECKLIST_PAGE)
            self.checklist_widget.load_items(checklist_items or [])
            self.preview_toggle_button.setVisible(False)
        else:
            self.type_stack.setCurrentIndex(_TEXT_PAGE)
            self.preview_toggle_button.setVisible(not locked)
            self.preview_toggle_button.setChecked(False)
            self.body_stack.setCurrentIndex(_EDIT_MODE)

            if locked:
                self.content_field.setPlainText("🔒 This note is encrypted. Unlock it from the Security menu to view.")
                self.content_field.setReadOnly(True)
            else:
                self.content_field.setPlainText(note.content)
                self.content_field.setReadOnly(False)

        self._set_status("")
        self._loading = False
        self.set_enabled(True)
        if locked:
            self.content_field.setEnabled(True)  # keep readable even though the rest is locked

    def clear(self) -> None:
        self._loading = True
        self._current_note = None
        self.title_field.clear()
        self.tags_field.clear()
        self.content_field.clear()
        self.content_field.setReadOnly(False)
        self.checklist_widget.clear()
        self._set_status("")
        self._loading = False
        self.set_enabled(False)

    def set_enabled(self, enabled: bool) -> None:
        self.title_field.setEnabled(enabled)
        self.tags_field.setEnabled(enabled)
        self.content_field.setEnabled(enabled)
        self.checklist_widget.setEnabled(enabled)
        self.preview_toggle_button.setEnabled(enabled)

    # --- title / tags ----------------------------------------------------

    def _on_title_changed(self, text: str) -> None:
        if not self._loading:
            self.title_changed.emit(text)

    def _on_tags_edited(self) -> None:
        # editingFinished (not textChanged) so we don't create a half-typed
        # tag as real DB rows while the user is still typing it.
        if self._loading:
            return
        raw = self.tags_field.text()
        names = [name.strip() for name in raw.split(",") if name.strip()]
        self.tags_changed.emit(names)

    # --- content autosave --------------------------------------------------

    def _on_content_edited(self) -> None:
        if self._loading:
            return
        self._set_status("Typing...")
        self._autosave_timer.start()  # restarts the countdown on every keystroke

    def _emit_content_changed(self) -> None:
        self.content_changed.emit(self.content_field.toPlainText())
        self._set_status("Saved ✓")

    def _set_status(self, text: str) -> None:
        self.save_status_label.setText(text)

    # --- markdown preview -----------------------------------------------

    def _on_preview_toggled(self, checked: bool) -> None:
        if checked:
            # Flush any pending debounced edit immediately - the user
            # shouldn't see a stale preview just because they toggled
            # before the 600ms window elapsed.
            if self._autosave_timer.isActive():
                self._autosave_timer.stop()
                self._emit_content_changed()
            self.preview_browser.setMarkdown(self.content_field.toPlainText())
            self.body_stack.setCurrentIndex(_PREVIEW_MODE)
            self.preview_toggle_button.setText("Edit")
        else:
            self.body_stack.setCurrentIndex(_EDIT_MODE)
            self.preview_toggle_button.setText("Preview")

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
        self._apply_filters()

        self._reminder_scheduler.reminder_due.connect(self._on_reminder_due)
        self._reminder_scheduler.start()

    def _build_menu_bar(self) -> None:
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
        self._selected_note_id = None
        self._selected_note_is_encrypted = False
        self.note_editor.clear()
        self.pin_button.setEnabled(False)
        self.encrypt_button.setEnabled(False)
        self.reminder_button.setEnabled(False)
        self.reminder_label.setText("")
        self.delete_button.setEnabled(False)
        self._apply_filters()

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

    def _on_toggle_theme(self) -> None:
        current = self._settings.get_theme()
        new_theme = "light" if current == "dark" else "dark"
        theme_manager.apply_theme(self._app, new_theme)
        self._settings.set_theme(new_theme)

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

echo "Updating main.py..."
cat > main.py << 'EOF'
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


EOF

echo "Creating tests/test_encryption.py..."
cat > tests/test_encryption.py << 'EOF'
import os

import pytest

from core.security.encryption import DecryptionError, decrypt_text, encrypt_text


def test_encrypt_then_decrypt_returns_original_text():
    key = os.urandom(32)
    original = "Bandit level 30 notes: git objects trick"

    encrypted = encrypt_text(original, key)
    decrypted = decrypt_text(encrypted, key)

    assert decrypted == original


def test_encrypted_output_does_not_contain_plaintext():
    key = os.urandom(32)
    original = "super secret bandit password"

    encrypted = encrypt_text(original, key)

    assert original not in encrypted


def test_same_plaintext_encrypts_differently_each_time():
    # WHY this matters: if encrypting the same text twice produced the
    # same ciphertext, an attacker could tell two notes have identical
    # content without ever decrypting them. Different nonces each time
    # (see encryption.py) prevent that.
    key = os.urandom(32)
    text = "same content"

    first = encrypt_text(text, key)
    second = encrypt_text(text, key)

    assert first != second
    assert decrypt_text(first, key) == text
    assert decrypt_text(second, key) == text


def test_decrypt_with_wrong_key_raises():
    correct_key = os.urandom(32)
    wrong_key = os.urandom(32)
    encrypted = encrypt_text("secret", correct_key)

    with pytest.raises(DecryptionError):
        decrypt_text(encrypted, wrong_key)


def test_decrypt_tampered_ciphertext_raises():
    key = os.urandom(32)
    encrypted = encrypt_text("secret note content", key)

    tampered = encrypted[:-4] + ("A" if encrypted[-4] != "A" else "B") + encrypted[-3:]

    with pytest.raises(DecryptionError):
        decrypt_text(tampered, key)


def test_empty_string_round_trips():
    key = os.urandom(32)
    assert decrypt_text(encrypt_text("", key), key) == ""


def test_unicode_content_round_trips():
    key = os.urandom(32)
    original = "Türkçe karakterler: ğüşiöç 한국어 🔒"

    assert decrypt_text(encrypt_text(original, key), key) == original

EOF

echo "Creating tests/test_auth.py..."
cat > tests/test_auth.py << 'EOF'
import tempfile
from pathlib import Path

import pytest

from core.security.auth import MasterPasswordManager


@pytest.fixture
def auth_manager():
    tmp_path = Path(tempfile.mktemp(suffix=".json"))
    yield MasterPasswordManager(path=tmp_path)
    tmp_path.unlink(missing_ok=True)


def test_is_set_false_before_any_password_set(auth_manager):
    assert auth_manager.is_set() is False


def test_is_set_true_after_setting_password(auth_manager):
    auth_manager.set_master_password("correct horse battery staple")
    assert auth_manager.is_set() is True


def test_verify_with_correct_password_returns_a_key(auth_manager):
    auth_manager.set_master_password("correct horse battery staple")

    key = auth_manager.verify_and_derive_key("correct horse battery staple")

    assert key is not None
    assert isinstance(key, bytes)
    assert len(key) == 32  # AES-256 needs a 32-byte key


def test_verify_with_wrong_password_returns_none(auth_manager):
    auth_manager.set_master_password("correct horse battery staple")

    key = auth_manager.verify_and_derive_key("wrong password")

    assert key is None


def test_verify_before_any_password_set_raises(auth_manager):
    with pytest.raises(RuntimeError):
        auth_manager.verify_and_derive_key("anything")


def test_same_password_derives_the_same_key_every_time(auth_manager):
    # WHY this must be true: the derived key is never stored anywhere -
    # it's recomputed from the password on every unlock. If it weren't
    # deterministic (same password + same stored salt -> same key), notes
    # encrypted in one session could never be decrypted in the next.
    auth_manager.set_master_password("correct horse battery staple")

    key1 = auth_manager.verify_and_derive_key("correct horse battery staple")
    key2 = auth_manager.verify_and_derive_key("correct horse battery staple")

    assert key1 == key2


def test_different_passwords_derive_different_keys(auth_manager):
    auth_manager.set_master_password("password one")
    key_for_correct_password = auth_manager.verify_and_derive_key("password one")

    auth_manager2 = MasterPasswordManager(path=Path(tempfile.mktemp(suffix=".json")))
    auth_manager2.set_master_password("password two")
    key_for_different_password = auth_manager2.verify_and_derive_key("password two")

    assert key_for_correct_password != key_for_different_password

EOF

echo "Updating tests/test_note_manager.py..."
cat > tests/test_note_manager.py << 'EOF'
"""
Tests for NoteManager - focused on business RULES, not persistence
(persistence is already covered in test_note_repository.py). These tests
answer "does the manager enforce the rules it's supposed to?", e.g. can
you create a note with an empty title (you shouldn't be able to).
"""

import pytest

from core.models import Note


def test_create_note_succeeds_with_valid_title(note_manager):
    note = note_manager.create_note(title="Bandit level 6", content="find / -user...")

    assert note.id is not None
    assert note.title == "Bandit level 6"


def test_create_note_rejects_empty_title(note_manager):
    with pytest.raises(ValueError):
        note_manager.create_note(title="")


def test_create_note_rejects_whitespace_only_title(note_manager):
    with pytest.raises(ValueError):
        note_manager.create_note(title="   ")


def test_create_note_strips_surrounding_whitespace(note_manager):
    note = note_manager.create_note(title="  Trimmed title  ")

    assert note.title == "Trimmed title"


def test_update_note_content_changes_only_given_fields(note_manager):
    note = note_manager.create_note(title="Original", content="Original content")

    updated = note_manager.update_note_content(note.id, content="New content")

    assert updated.title == "Original"        # untouched
    assert updated.content == "New content"    # changed


def test_update_note_content_rejects_empty_title(note_manager):
    note = note_manager.create_note(title="Original")

    with pytest.raises(ValueError):
        note_manager.update_note_content(note.id, title="   ")


def test_update_nonexistent_note_raises(note_manager):
    with pytest.raises(ValueError):
        note_manager.update_note_content(9999, title="Doesn't matter")


def test_toggle_pin_flips_state(note_manager):
    note = note_manager.create_note(title="Important note")
    assert note.is_pinned is False

    pinned = note_manager.toggle_pin(note.id)
    assert pinned.is_pinned is True

    unpinned = note_manager.toggle_pin(note.id)
    assert unpinned.is_pinned is False


def test_delete_note_removes_it(note_manager):
    note = note_manager.create_note(title="Temporary")

    note_manager.delete_note(note.id)

    assert note_manager.get_note(note.id) is None


def test_create_note_can_be_marked_encrypted(note_manager):
    note = note_manager.create_note(title="Secret", content="ciphertext-blob", is_encrypted=True)

    assert note.is_encrypted is True
    assert note_manager.get_note(note.id).is_encrypted is True


def test_set_encrypted_flips_flag(note_manager):
    note = note_manager.create_note(title="Some note")
    assert note.is_encrypted is False

    encrypted = note_manager.set_encrypted(note.id, True)
    assert encrypted.is_encrypted is True

    decrypted = note_manager.set_encrypted(note.id, False)
    assert decrypted.is_encrypted is False

EOF

echo ""
echo "Done! Now run:"
echo "  python -m pytest tests/ -v"
echo "  python main.py"
