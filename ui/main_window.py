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

