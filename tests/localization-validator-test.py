#!/usr/bin/env python3
import pathlib
import shutil
import subprocess
import sys
import tempfile

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
validator = root / "tests" / "localization-resource-test.py"


def rejected(mutator, expected: str) -> None:
    with tempfile.TemporaryDirectory(prefix="ed-localization-validator-") as temporary:
        scratch = pathlib.Path(temporary)
        shutil.copytree(root / "localization", scratch / "localization")
        mutator(scratch / "localization" / "zz.lproj")
        result = subprocess.run(
            [sys.executable, str(validator), str(scratch)], text=True,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        assert result.returncode != 0, f"validator accepted malformed pack: {result.stdout}"
        assert expected in result.stdout, result.stdout


def invalid_escape(pack: pathlib.Path) -> None:
    shutil.copytree(root / "localization" / "en.lproj", pack)
    path = pack / "Localizable.strings"
    path.write_text(path.read_text().replace('"language.name" = "English";',
        '"language.name" = "\\UZZZZ";'), encoding="utf-8")


def unknown_directive(pack: pathlib.Path) -> None:
    shutil.copytree(root / "localization" / "en.lproj", pack)
    path = pack / "Localizable.strings"
    path.write_text(path.read_text().replace('"tray.charge" = "Charge: %@";',
        '"tray.charge" = "Charge: %@ %n";'), encoding="utf-8")


def incompatible_plural(pack: pathlib.Path) -> None:
    shutil.copytree(root / "localization" / "en.lproj", pack)
    path = pack / "Localizable.stringsdict"
    text = path.read_text(encoding="utf-8").replace(
        "<key>NSStringFormatValueTypeKey</key>\n      <string>d</string>",
        "<key>NSStringFormatValueTypeKey</key>\n      <string>@</string>", 1)
    path.write_text(text, encoding="utf-8")

def unsafe_plural(pack: pathlib.Path) -> None:
    shutil.copytree(root / "localization" / "en.lproj", pack)
    path = pack / "Localizable.stringsdict"
    path.write_text(path.read_text(encoding="utf-8").replace("%d sample", "%n sample", 1), encoding="utf-8")

def broken_reference(pack: pathlib.Path) -> None:
    shutil.copytree(root / "localization" / "en.lproj", pack)
    path = pack / "Localizable.stringsdict"
    path.write_text(path.read_text(encoding="utf-8").replace("%#@count@", "%#@missing@", 1), encoding="utf-8")

def missing_category(pack: pathlib.Path) -> None:
    shutil.copytree(root / "localization" / "en.lproj", pack)
    path = pack / "Localizable.stringsdict"
    text = path.read_text(encoding="utf-8").replace("      <key>many</key><string>%d samples</string>\n", "", 1)
    path.write_text(text, encoding="utf-8")

rejected(invalid_escape, "invalid Localizable.strings")
rejected(unknown_directive, "unsupported format directive")
rejected(incompatible_plural, "invalid stringsdict plural type")
rejected(unsafe_plural, "unsupported format directive")
rejected(broken_reference, "broken stringsdict variable reference")
rejected(missing_category, "stringsdict schema mismatch")
print("PASS: malformed strings, unsafe directives and incompatible plurals are rejected")
