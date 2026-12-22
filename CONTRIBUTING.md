# Build and test

Use an Apple Silicon Mac with a graphical login, macOS 14+, Python 3.12+ and a recent Xcode toolchain (Swift 6, macOS SDK, `hdiutil`, `qlmanage`). The Python dependencies are for DMG creation only. The test scripts currently target arm64. From a clean source tree:

```bash
bash test.sh
bash dashboard/test.sh
python3 tests/localization-resource-test.py .
python3 tests/localization-packaging-test.py .
python3 -m venv "$TMPDIR/energy-dmg-env"
source "$TMPDIR/energy-dmg-env/bin/activate"
python3 -m pip install dmgbuild==2.0.0 ds-store==1.3.4 mac-alias==2.2.4
bash packaging/build.sh "$PWD/dist"
(cd dist && shasum -a 256 -c SHA256SUMS)
```

Use a new output directory every time. The packager cross-compiles both executables, checks each read-only image, and probes the agent on the host architecture. It does not register a service. Do not run these builds over a legacy installation.

Before release, test in a clean account on both chip families: decline monitoring, opt in via the menu, approve in System Settings if prompted, verify live samples after 20 seconds, close and reopen, log out and back in, then unregister and check removal. Check Gatekeeper on a quarantined Developer ID signed and notarized download. Do not publish local preview images as trusted builds.

Keep changes focused. Include a regression test and synthetic screenshots for visual changes. Run `gitleaks dir . --redact` before submitting. Never attach real process lists, private archives or signing material.

Translations are data-only contributions. Follow [LOCALIZATION.md](LOCALIZATION.md): add one complete `localization/<language>.lproj` directory and do not modify Swift or packaging code. CI validates exact key and placeholder parity and proves that a newly merged language is discovered and copied into both application bundles automatically.
