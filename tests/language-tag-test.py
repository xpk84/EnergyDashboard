#!/usr/bin/env python3
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "shared"))
from language_tag import is_language_tag

valid = [
    "en", "ru", "en-US", "zh-Hant-TW", "sr-Latn-RS", "de-CH-1901",
    "en-u-ca-gregory", "sl-rozaj-biske-1994", "x-private", "i-klingon",
]
invalid = [
    "", "not a tag", "en-US-US", "en-Latn-Latn", "de-1901-1901",
    "en-u-ca-u-nu", "en-u", "x", "en--US", "1n-US",
]
for tag in valid:
    assert is_language_tag(tag), f"valid tag rejected: {tag}"
for tag in invalid:
    assert not is_language_tag(tag), f"invalid tag accepted: {tag}"
print("PASS: RFC 5646 structural language-tag corpus")
