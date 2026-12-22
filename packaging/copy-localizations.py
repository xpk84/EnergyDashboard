#!/usr/bin/env python3
import pathlib
import plistlib
import shutil
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "shared"))
from language_tag import is_language_tag

source = pathlib.Path(sys.argv[1]).resolve()
resources = pathlib.Path(sys.argv[2]).resolve()
plist = pathlib.Path(sys.argv[3]).resolve()

packs = sorted(path for path in source.glob("*.lproj") if path.is_dir())
languages = [path.stem for path in packs]
invalid = [language for language in languages if not is_language_tag(language)]
if invalid:
    raise SystemExit(f"invalid BCP 47 language identifiers: {invalid}")
if "en" not in languages:
    raise SystemExit("English localization is required")
for pack in packs:
    if not (pack / "Localizable.strings").is_file():
        raise SystemExit(f"missing Localizable.strings in {pack}")
    destination = resources / pack.name
    if destination.exists():
        shutil.rmtree(destination)
    shutil.copytree(pack, destination)

with plist.open("rb") as handle:
    info = plistlib.load(handle)
info["CFBundleDevelopmentRegion"] = "en"
info["CFBundleLocalizations"] = languages
with plist.open("wb") as handle:
    plistlib.dump(info, handle, sort_keys=False)
