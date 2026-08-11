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

