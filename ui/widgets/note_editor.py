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

