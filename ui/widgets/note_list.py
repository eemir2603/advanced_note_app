"""
NoteListModel + NoteListWidget

WHY a QAbstractListModel instead of manually adding/removing QListWidgetItems:
If we manually build QListWidgetItem for every note, every "note added" or
"note deleted" event means we write imperative code to keep the widget in
sync with the data ("find this item, remove it, insert this other one").
A QAbstractListModel flips that around: the model just holds the list of
Note objects, and Qt's QListView renders whatever the model currently says.
This also gives us QSortFilterProxyModel for free later (Step 5's search/tag
filtering) instead of writing our own filtering loop.

WHY this file only imports core.models.Note (not NoteManager):
The model is a dumb "list of notes -> rows" translator. It doesn't know how
notes get created or deleted - that's MainWindow's job, coordinating with
NoteManager. Keeping the model dumb makes it trivial to test and reuse.
"""

from PySide6.QtCore import QAbstractListModel, QModelIndex, Qt, Signal
from PySide6.QtWidgets import QListView

from core.models import Note


class NoteListModel(QAbstractListModel):
    def __init__(self, notes: list[Note] | None = None):
        super().__init__()
        self._notes: list[Note] = notes or []

    def rowCount(self, parent=QModelIndex()) -> int:
        return len(self._notes)

    def data(self, index: QModelIndex, role: int = Qt.DisplayRole):
        if not index.isValid():
            return None
        note = self._notes[index.row()]

        if role == Qt.DisplayRole:
            # Pinned notes get a pin marker so they're visually obvious in
            # the list without needing a custom delegate yet.
            prefix = "📌 " if note.is_pinned else ""
            return f"{prefix}{note.title}"

        if role == Qt.UserRole:
            # Lets the view retrieve the full Note object (not just its
            # display text) when the user clicks a row - see
            # MainWindow._on_note_selected.
            return note

        return None

    def set_notes(self, notes: list[Note]) -> None:
        """Replace the entire list and tell every connected view to redraw.
        WHY beginResetModel/endResetModel instead of just reassigning
        self._notes: without them, the QListView doesn't know the data
        changed and keeps showing stale rows."""
        self.beginResetModel()
        self._notes = notes
        self.endResetModel()

    def note_at(self, row: int) -> Note:
        return self._notes[row]


class NoteListWidget(QListView):
    """Thin wrapper around QListView + NoteListModel so MainWindow doesn't
    need to know Qt model/view plumbing details - it just calls
    refresh(notes) and connects to note_selected."""

    note_selected = Signal(Note)

    def __init__(self):
        super().__init__()
        self._model = NoteListModel()
        self.setModel(self._model)
        self.clicked.connect(self._on_row_clicked)

    def refresh(self, notes: list[Note]) -> None:
        self._model.set_notes(notes)

    def _on_row_clicked(self, index: QModelIndex) -> None:
        note = self._model.note_at(index.row())
        self.note_selected.emit(note)