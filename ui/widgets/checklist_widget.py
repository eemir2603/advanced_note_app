"""
ChecklistWidget — renders a note's checklist items as real checkboxes with
an "add item" field at the bottom.

WHY this is a separate widget from NoteEditorWidget rather than one giant
widget handling both text and checklist notes:
A text note and a checklist note have fundamentally different content
shapes (one big string vs. a list of discrete items). Cramming both into
one widget would mean a pile of "if note_type == checklist" branches
scattered through the code. Instead, MainWindow just shows whichever
widget matches the note's type - each widget stays simple and only knows
about its own shape of data.

WHY each row is rebuilt from scratch on every load_items() call instead of
being individually updated:
Checklists are small (tens of items, not thousands), so the simplicity of
"clear everything, redraw everything" outweighs the performance cost. If
checklists ever need to hold hundreds of items, this would be worth
revisiting with a proper QAbstractListModel like note_list.py already
does for notes.
"""

from PySide6.QtCore import Signal
from PySide6.QtWidgets import (
    QCheckBox,
    QHBoxLayout,
    QLineEdit,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from core.models import ChecklistItem


class ChecklistWidget(QWidget):
    item_added = Signal(str)                # text of new item
    item_toggled = Signal(int)               # item_id
    item_text_edited = Signal(int, str)      # item_id, new_text
    item_deleted = Signal(int)               # item_id

    def __init__(self):
        super().__init__()
        self._loading = False

        self.items_layout = QVBoxLayout()

        self.new_item_field = QLineEdit()
        self.new_item_field.setPlaceholderText("Add an item and press Enter...")
        self.new_item_field.returnPressed.connect(self._on_new_item_submitted)

        outer_layout = QVBoxLayout(self)
        outer_layout.addLayout(self.items_layout)
        outer_layout.addWidget(self.new_item_field)
        outer_layout.addStretch()

    def load_items(self, items: list[ChecklistItem]) -> None:
        self._loading = True
        self._clear_rows()
        for item in items:
            self._add_row(item)
        self._loading = False

    def clear(self) -> None:
        self._loading = True
        self._clear_rows()
        self._loading = False

    def _add_row(self, item: ChecklistItem) -> None:
        checkbox = QCheckBox()
        checkbox.setChecked(item.is_checked)
        checkbox.stateChanged.connect(lambda _state, item_id=item.id: self._on_toggle(item_id))

        text_field = QLineEdit(item.text)
        text_field.editingFinished.connect(
            lambda item_id=item.id, field=text_field: self._on_text_edited(item_id, field)
        )

        delete_button = QPushButton("✕")
        delete_button.setFixedWidth(28)
        delete_button.clicked.connect(lambda _checked=False, item_id=item.id: self.item_deleted.emit(item_id))

        row = QHBoxLayout()
        row.addWidget(checkbox)
        row.addWidget(text_field, stretch=1)
        row.addWidget(delete_button)
        self.items_layout.addLayout(row)

    def _clear_rows(self) -> None:
        while self.items_layout.count():
            child_layout = self.items_layout.takeAt(0)
            if child_layout.layout() is not None:
                self._delete_layout(child_layout.layout())

    @staticmethod
    def _delete_layout(layout) -> None:
        while layout.count():
            item = layout.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.deleteLater()

    def _on_new_item_submitted(self) -> None:
        text = self.new_item_field.text().strip()
        if text:
            self.item_added.emit(text)
            self.new_item_field.clear()

    def _on_toggle(self, item_id: int) -> None:
        if not self._loading:
            self.item_toggled.emit(item_id)

    def _on_text_edited(self, item_id: int, field: QLineEdit) -> None:
        if not self._loading:
            self.item_text_edited.emit(item_id, field.text())

