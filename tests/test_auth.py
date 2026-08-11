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

