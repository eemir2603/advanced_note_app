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

