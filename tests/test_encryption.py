import os

import pytest

from core.security.encryption import DecryptionError, decrypt_text, encrypt_text


def test_encrypt_then_decrypt_returns_original_text():
    key = os.urandom(32)
    original = "Bandit level 30 notes: git objects trick"

    encrypted = encrypt_text(original, key)
    decrypted = decrypt_text(encrypted, key)

    assert decrypted == original


def test_encrypted_output_does_not_contain_plaintext():
    key = os.urandom(32)
    original = "super secret bandit password"

    encrypted = encrypt_text(original, key)

    assert original not in encrypted


def test_same_plaintext_encrypts_differently_each_time():
    # WHY this matters: if encrypting the same text twice produced the
    # same ciphertext, an attacker could tell two notes have identical
    # content without ever decrypting them. Different nonces each time
    # (see encryption.py) prevent that.
    key = os.urandom(32)
    text = "same content"

    first = encrypt_text(text, key)
    second = encrypt_text(text, key)

    assert first != second
    assert decrypt_text(first, key) == text
    assert decrypt_text(second, key) == text


def test_decrypt_with_wrong_key_raises():
    correct_key = os.urandom(32)
    wrong_key = os.urandom(32)
    encrypted = encrypt_text("secret", correct_key)

    with pytest.raises(DecryptionError):
        decrypt_text(encrypted, wrong_key)


def test_decrypt_tampered_ciphertext_raises():
    key = os.urandom(32)
    encrypted = encrypt_text("secret note content", key)

    tampered = encrypted[:-4] + ("A" if encrypted[-4] != "A" else "B") + encrypted[-3:]

    with pytest.raises(DecryptionError):
        decrypt_text(tampered, key)


def test_empty_string_round_trips():
    key = os.urandom(32)
    assert decrypt_text(encrypt_text("", key), key) == ""


def test_unicode_content_round_trips():
    key = os.urandom(32)
    original = "Türkçe karakterler: ğüşiöç 한국어 🔒"

    assert decrypt_text(encrypt_text(original, key), key) == original

