#!/usr/bin/env python3
import pathlib
import plistlib
import re
import subprocess
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "shared"))
from language_tag import is_language_tag

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
localization = root / "localization"
required = {"en", "ru"}

def fail(message: str) -> None:
    raise SystemExit(f"FAIL: {message}")

packs = {path.name.removesuffix(".lproj"): path for path in localization.glob("*.lproj") if path.is_dir()}
invalid_languages = sorted(language for language in packs if not is_language_tag(language))
if invalid_languages:
    fail(f"invalid BCP 47 language identifiers: {invalid_languages}")
if not required <= packs.keys():
    fail(f"required language packs are missing: {sorted(required - packs.keys())}")

entry = re.compile(r'^\s*"((?:[^"\\]|\\.)+)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;\s*$')
escape = re.compile(r'\\(?:[\\"nrt]|[0-7]{1,3}|u[0-9A-Fa-f]{4}|U[0-9A-Fa-f]{8})')
placeholder = re.compile(r'%(?:\d+\$)?(?:[-+ #0]*)(?:\d+|\*)?(?:\.\d+|\.\*)?(?:hh|h|ll|l|q|z|t|j)?[@diuoxXfFeEgGaAcCsSp]')
directive = re.compile(r'%(?:%|(?:\d+\$)?(?:[-+ #0]*)(?:\d+|\*)?(?:\.\d+|\.\*)?(?:hh|h|ll|l|q|z|t|j)?[@diuoxXfFeEgGaAcCsSp])')

def valid_escapes(value: str) -> bool:
    position = 0
    while True:
        slash = value.find("\\", position)
        if slash < 0:
            return True
        match = escape.match(value, slash)
        if match is None:
            return False
        position = match.end()

def load_strings(path: pathlib.Path) -> dict[str, str]:
    result = subprocess.run(["plutil", "-lint", str(path)], text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode != 0:
        fail(f"invalid Localizable.strings {path}: {result.stdout.strip()}")
    found: dict[str, str] = {}
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        stripped = line.strip()
        if not stripped or stripped.startswith("/*") or stripped.startswith("//"):
            continue
        match = entry.match(line)
        if not match:
            fail(f"invalid .strings entry at {path}:{number}")
            raise AssertionError("unreachable")
        key, value = match.groups()
        if not valid_escapes(key) or not valid_escapes(value):
            fail(f"invalid Localizable.strings escape at {path}:{number}")
        if key in found:
            fail(f"duplicate key {key!r} in {path}")
        found[key] = value
    return found

def placeholders(value: str, language: str, key: str) -> list[str]:
    stripped = directive.sub("", value.replace("%%", ""))
    if re.search(r'%(?:\d+\$)?[-+ #0\d.*hlqztj]*[A-Za-z@]', stripped):
        fail(f"unsupported format directive in {language} key {key}")
    return placeholder.findall(value)

plural_categories = {"zero", "one", "two", "few", "many", "other"}

def stringsdict_schema(path: pathlib.Path) -> dict[str, tuple[str, str, str, frozenset[str]]]:
    with path.open("rb") as handle:
        document = plistlib.load(handle)
    schema: dict[str, tuple[str, str, str, frozenset[str]]] = {}
    if not isinstance(document, dict):
        fail(f"invalid stringsdict root {path}")
    for key, entry_value in document.items():
        if not isinstance(key, str) or not isinstance(entry_value, dict):
            fail(f"invalid stringsdict entry {path}:{key!r}")
        format_value = entry_value.get("NSStringLocalizedFormatKey")
        variables = [(name, value) for name, value in entry_value.items()
                     if name != "NSStringLocalizedFormatKey" and isinstance(value, dict)]
        if not isinstance(format_value, str) or len(variables) != 1:
            fail(f"invalid stringsdict plural {path}:{key}")
        variable_name, variable = variables[0]
        if format_value != f"%#@{variable_name}@":
            fail(f"broken stringsdict variable reference {path}:{key}")
        value_type = str(variable.get("NSStringFormatValueTypeKey"))
        if variable.get("NSStringFormatSpecTypeKey") != "NSStringPluralRuleType" or value_type != "d":
            fail(f"invalid stringsdict plural type {path}:{key}")
        categories = frozenset(name for name in variable if name in plural_categories)
        if "other" not in categories:
            fail(f"stringsdict plural lacks other category {path}:{key}")
        for category in categories:
            value = variable.get(category)
            if not isinstance(value, str):
                fail(f"invalid stringsdict value {path}:{key}:{category}")
            parsed = placeholders(value, path.parent.stem, f"{key}:{category}")
            if parsed != ["%d"]:
                fail(f"stringsdict placeholder mismatch in {path}:{key}:{category}")
        schema[key] = (str(variable.get("NSStringFormatSpecTypeKey")), value_type,
                       variable_name, categories)
    return schema

english = load_strings(packs["en"] / "Localizable.strings")
english_plural_path = packs["en"] / "Localizable.stringsdict"
english_plurals = stringsdict_schema(english_plural_path) if english_plural_path.exists() else {}
if not english:
    fail("English pack is empty")
for language, directory in sorted(packs.items()):
    strings_path = directory / "Localizable.strings"
    if not strings_path.is_file():
        fail(f"{language} has no Localizable.strings")
    strings = load_strings(strings_path)
    if set(strings) != set(english):
        fail(f"{language} key parity differs: missing={sorted(set(english)-set(strings))}, extra={sorted(set(strings)-set(english))}")
    for key in english:
        if placeholders(strings[key], language, key) != placeholders(english[key], "en", key):
            fail(f"{language} placeholder mismatch for {key}")
    plural_path = directory / "Localizable.stringsdict"
    plurals = stringsdict_schema(plural_path) if plural_path.exists() else {}
    if set(plurals) != set(english_plurals):
        fail(f"{language} stringsdict schema mismatch")
    for key in english_plurals:
        expected = english_plurals[key]
        actual = plurals[key]
        if actual[:3] != expected[:3] or not expected[3] <= actual[3]:
            fail(f"{language} stringsdict schema mismatch")

required_keys = {
    "language.english", "language.russian", "settings.language",
    "tray.charge", "tray.power", "tray.openDashboard", "common.settings",
    "nav.discharge", "nav.charge", "nav.energyBalance",
}
if not required_keys <= english.keys():
    fail(f"English pack lacks required keys: {sorted(required_keys - english.keys())}")
print(f"PASS: {len(packs)} language packs, {len(english)} keys, exact key and placeholder parity")
