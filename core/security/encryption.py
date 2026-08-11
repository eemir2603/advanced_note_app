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

