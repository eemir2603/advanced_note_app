"""
NoteEditorWidget — title field + content area for the currently selected note.

WHY it emits signals instead of calling NoteManager directly:
This widget shouldn't know NoteManager exists. Its only job is "let the user
type, and tell whoever's listening when something changed." MainWindow is
the one that owns the NoteManager and decides what "content_changed" means
(right now: save immediately - Step 6 will make this debounced autosave
instead, and this widget won't need to change AT ALL for that).
"""

from PySide6.QtCore import Signal
from PySide6.QtWidgets import QLineEdit, QTextEdit, QVBoxLayout, QWidget

from core.models import Note


class NoteEditorWidget(QWidget):
    title_changed = Signal(str)
    content_changed = Signal(str)
    tags_changed = Signal(list)  # list[str] - tag names typed by the user

    def __init__(self):
        super().__init__()
        self._current_note: Note | None = None
        self._loading = False  # guards against emitting signals while we're
                                # programmatically filling the fields (see
                                # load_note) - otherwise loading a note would
                                # look like "the user edited it"

        self.title_field = QLineEdit()
        self.title_field.setPlaceholderText("Note title...")
        self.title_field.textChanged.connect(self._on_title_changed)

        self.tags_field = QLineEdit()
        self.tags_field.setPlaceholderText("Tags, comma separated (e.g. school, project)")
        self.tags_field.editingFinished.connect(self._on_tags_edited)

        self.content_field = QTextEdit()
        self.content_field.setPlaceholderText("Write your note here...")
        self.content_field.textChanged.connect(self._on_content_changed)

        layout = QVBoxLayout(self)
        layout.addWidget(self.title_field)
        layout.addWidget(self.tags_field)
        layout.addWidget(self.content_field)

        self.set_enabled(False)  # nothing selected yet on startup

    def load_note(self, note: Note, tag_names: list[str] | None = None) -> None:
        self._loading = True
        self._current_note = note
        self.title_field.setText(note.title)
        self.content_field.setPlainText(note.content)
        self.tags_field.setText(", ".join(tag_names or []))
        self._loading = False
        self.set_enabled(True)

    def clear(self) -> None:
        self._loading = True
        self._current_note = None
        self.title_field.clear()
        self.content_field.clear()
        self.tags_field.clear()
        self._loading = False
        self.set_enabled(False)

    def set_enabled(self, enabled: bool) -> None:
        self.title_field.setEnabled(enabled)
        self.content_field.setEnabled(enabled)
        self.tags_field.setEnabled(enabled)

    def _on_title_changed(self, text: str) -> None:
        if not self._loading:
            self.title_changed.emit(text)

    def _on_content_changed(self) -> None:
        if not self._loading:
            self.content_changed.emit(self.content_field.toPlainText())

    def _on_tags_edited(self) -> None:
        # WHY editingFinished (fires on Enter/focus-loss) instead of
        # textChanged for tags: re-parsing "school, proj" into tags on
        # every single keystroke would create a half-typed tag ("proj")
        # as a real tag in the database before the user finishes typing.
        # Waiting until they're done editing avoids junk tags.
        if self._loading:
            return
        raw = self.tags_field.text()
        names = [name.strip() for name in raw.split(",") if name.strip()]
        self.tags_changed.emit(names)

