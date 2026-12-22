#!/usr/bin/env python3
"""RFC 5646 structural language-tag validation (registry-independent)."""

import re

_ALNUM = re.compile(r"^[A-Za-z0-9]+$")
_ALPHA = re.compile(r"^[A-Za-z]+$")
_DIGIT = re.compile(r"^[0-9]+$")
_GRANDFATHERED = {
    "art-lojban", "cel-gaulish", "en-gb-oed", "i-ami", "i-bnn", "i-default",
    "i-enochian", "i-hak", "i-klingon", "i-lux", "i-mingo", "i-navajo",
    "i-pwn", "i-tao", "i-tay", "i-tsu", "no-bok", "no-nyn", "sgn-be-fr",
    "sgn-be-nl", "sgn-ch-de", "zh-guoyu", "zh-hakka", "zh-min", "zh-min-nan",
    "zh-xiang",
}


def _alpha(value: str, minimum: int, maximum: int) -> bool:
    return minimum <= len(value) <= maximum and bool(_ALPHA.fullmatch(value))


def _alnum(value: str, minimum: int, maximum: int) -> bool:
    return minimum <= len(value) <= maximum and bool(_ALNUM.fullmatch(value))


def is_language_tag(tag: str) -> bool:
    """Return whether tag is structurally well-formed under RFC 5646 section 2.1."""
    if not isinstance(tag, str) or not tag or tag.startswith("-") or tag.endswith("-"):
        return False
    parts = tag.split("-")
    if any(not part or not part.isascii() for part in parts):
        return False
    lower = tag.lower()
    if lower in _GRANDFATHERED:
        return True
    if parts[0].lower() == "x":
        return len(parts) > 1 and all(_alnum(part, 1, 8) for part in parts[1:])

    index = 0
    language = parts[index]
    if _alpha(language, 2, 3):
        index += 1
        extlangs = 0
        while index < len(parts) and extlangs < 3 and _alpha(parts[index], 3, 3):
            extlangs += 1
            index += 1
    elif _alpha(language, 4, 4) or _alpha(language, 5, 8):
        index += 1
    else:
        return False

    if index < len(parts) and _alpha(parts[index], 4, 4):
        index += 1
    if index < len(parts) and (
        _alpha(parts[index], 2, 2) or (len(parts[index]) == 3 and _DIGIT.fullmatch(parts[index]))
    ):
        index += 1

    variants: set[str] = set()
    while index < len(parts):
        part = parts[index]
        variant = _alnum(part, 5, 8) or (
            len(part) == 4 and part[0].isdigit() and _alnum(part[1:], 3, 3)
        )
        if not variant:
            break
        canonical = part.lower()
        if canonical in variants:
            return False
        variants.add(canonical)
        index += 1

    singletons: set[str] = set()
    while index < len(parts) and len(parts[index]) == 1 and parts[index].lower() != "x":
        singleton = parts[index].lower()
        if not _alnum(singleton, 1, 1) or singleton in singletons:
            return False
        singletons.add(singleton)
        index += 1
        start = index
        while index < len(parts) and _alnum(parts[index], 2, 8):
            index += 1
        if index == start:
            return False

    if index < len(parts) and parts[index].lower() == "x":
        index += 1
        start = index
        while index < len(parts) and _alnum(parts[index], 1, 8):
            index += 1
        if index == start:
            return False

    return index == len(parts)
