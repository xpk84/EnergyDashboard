#!/usr/bin/env python3
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
script = root / "packaging" / "copy-localizations.py"
with tempfile.TemporaryDirectory(prefix="ed-localization-package-") as temporary:
    scratch = pathlib.Path(temporary)
    source = scratch / "localization"
    shutil.copytree(root / "localization", source)
    community = source / "zz.lproj"
    shutil.copytree(source / "en.lproj", community)
    strings = community / "Localizable.strings"
    strings.write_text(strings.read_text(encoding="utf-8").replace(
        '"language.name" = "English";', '"language.name" = "Community Test";'), encoding="utf-8")

    for bundle in (scratch / "outer", scratch / "nested"):
        resources = bundle / "Contents" / "Resources"
        resources.mkdir(parents=True)
        plist = bundle / "Contents" / "Info.plist"
        with plist.open("wb") as handle:
            plistlib.dump({"CFBundleDevelopmentRegion": "legacy"}, handle)
        subprocess.run([sys.executable, str(script), str(source), str(resources), str(plist)], check=True)
        with plist.open("rb") as handle:
            info = plistlib.load(handle)
        assert info["CFBundleDevelopmentRegion"] == "en"
        assert info["CFBundleLocalizations"] == ["en", "ru", "zz"]
        for language in info["CFBundleLocalizations"]:
            assert (resources / f"{language}.lproj" / "Localizable.strings").is_file()
            assert (resources / f"{language}.lproj" / "Localizable.stringsdict").is_file()

    harness = scratch / "Discovery.swift"
    harness.write_text('''
import Foundation
@main struct Discovery {
  static func main() {
    let localization = Localization(resourcesURL: URL(fileURLWithPath: CommandLine.arguments[1]))
    guard localization.availableLanguages.map(\\.identifier) == ["en", "ru", "zz"] else { exit(1) }
    guard localization.text("language.name", language: "zz") == "Community Test" else { exit(1) }
  }
}
''', encoding="utf-8")
    binary = scratch / "discovery"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-warnings-as-errors",
                    str(root / "shared" / "Localization.swift"), str(harness), "-licucore", "-o", str(binary)], check=True)
    subprocess.run([str(binary), str(scratch / "outer" / "Contents" / "Resources")], check=True)

    invalid = source / "not a tag.lproj"
    shutil.copytree(source / "en.lproj", invalid)
    result = subprocess.run([sys.executable, str(script), str(source),
        str(scratch / "invalid" / "Resources"), str(scratch / "outer" / "Contents" / "Info.plist")],
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    assert result.returncode != 0 and "invalid BCP 47" in result.stdout

    shutil.rmtree(invalid)
    extended = source / "en-u-ca-gregory.lproj"
    shutil.copytree(source / "en.lproj", extended)
    subprocess.run([sys.executable, str(script), str(source),
        str(scratch / "extended" / "Resources"), str(scratch / "outer" / "Contents" / "Info.plist")], check=True)

    romanian = source / "ro.lproj"
    shutil.copytree(source / "en.lproj", romanian)
    stringsdict = romanian / "Localizable.stringsdict"
    text = stringsdict.read_text(encoding="utf-8")
    start = text.index("  <key>settings.sessions</key>")
    end = text.index("  <key>settings.closedSessions</key>")
    replacement = '''  <key>settings.sessions</key>
  <dict><key>NSStringLocalizedFormatKey</key><string>%#@count@</string><key>count</key><dict>
    <key>NSStringFormatSpecTypeKey</key><string>NSStringPluralRuleType</string>
    <key>NSStringFormatValueTypeKey</key><string>d</string>
    <key>one</key><string>%d sesiune</string><key>few</key><string>%d de sesiuni</string>
    <key>other</key><string>%d sesiuni</string><key>zero</key><string>%d sesiuni</string>
    <key>two</key><string>%d sesiuni</string><key>many</key><string>%d sesiuni</string>
  </dict></dict>
'''
    stringsdict.write_text(text[:start] + replacement + text[end:], encoding="utf-8")
    plural_binary = scratch / "plural-probe"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-warnings-as-errors",
        str(root / "shared" / "Localization.swift"), str(root / "tests" / "LocalizationPluralProbe.swift"),
        "-licucore", "-o", str(plural_binary)], check=True)
    subprocess.run([str(plural_binary), "ro", str(source)], check=True)

print("PASS: a merged community language is automatically packaged into both bundles")
