# Adding a language

Energy Dashboard keeps translations outside Swift code. A language merged into the repository is discovered by the normal build, copied into both application bundles, and listed automatically in **Settings → Language**.

## Add a pack

1. Copy `localization/en.lproj` to `localization/<language-code>.lproj`. Use a BCP 47 language identifier such as `de`, `fr`, `pt-BR`, or `zh-Hans`.
2. Translate only the values in `Localizable.strings`. Keep every key unchanged.
3. Set `language.name` to the language's native display name, for example `Deutsch` or `Français`.
4. Copy and translate `Localizable.stringsdict` when it exists. Preserve all dictionary keys and printf value types.
5. Run:

       python3 tests/localization-resource-test.py .
       python3 tests/localization-packaging-test.py .
       bash dashboard/test.sh

6. Submit the new `<language-code>.lproj` directory in a pull request. No Swift, plist, or packaging change should be necessary.

## Contract

- English is the complete source language and runtime fallback.
- Every pack must contain exactly the same `Localizable.strings` keys as English.
- Placeholders such as `%@`, `%d`, and positional variants must match English exactly.
- Do not translate CSV headers or event values, command-line flags, bundle identifiers, notification names, socket names, or wire-protocol values.
- Keep the product name **Energy Dashboard** unchanged.
- Translate accessibility labels, tooltips, alerts, menus, chart labels, units, and plural forms.
- Use UTF-8 text files and one semantic key per line.

CI rejects missing keys, extra keys, invalid property lists, and placeholder mismatches. It also creates a synthetic third language and proves that the unchanged packaging path includes it in both the outer agent and nested Dashboard bundles.
