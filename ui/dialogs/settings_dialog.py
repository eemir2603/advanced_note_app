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

