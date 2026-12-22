# Energy Dashboard 0.8.0

## Release 0.8.0 gates

Require `bash test.sh` and `bash dashboard/test.sh` on the release SHA. Check the CI downloads with `shasum -a 256 -c SHA256SUMS` and `hdiutil verify` for each DMG. On read-only mounts, run `bash packaging/check.sh` with the app path and expected architectures. Require 0.8.0/80, matching English and Russian resources and valid signatures in both bundles. Check the tag target, download the published files again and compare every byte with CI.

## Monitoring control gates

Run the MenuTest harness from `dashboard/test.sh` with isolated defaults and a fake service. Exercise the warning action, consent/cancel, stop, approval, unavailable status, loss and recovery of live IPC, independent viewer login, language rebuild, and hit testing across all modes at 900, 1090 and 1140 pt. Test both languages. Verify resources with `python3 tests/localization-resource-test.py .`, compile the production viewer via `bash packaging/build.sh "$out"` with a fresh absolute output directory and verify SHA256SUMS. A synthetic approval is not OS approval.

## Localization gates

1. Resource RED/GREEN: require complete `en.lproj` and `ru.lproj` packs; parse `.strings`/`.stringsdict`; reject duplicate or missing keys and mismatched printf placeholders.
2. Default/fallback: an empty preference selects English even on a Russian host; a missing/unsupported saved language and a missing translated key resolve through English.
3. Community discovery: add a scratch `zz.lproj` pack, run the unmodified pack discovery/copy path, and require it in both outer and nested bundle resources and in the language list.
4. Runtime switch: changing English ↔ Russian persists through shared preferences, updates the agent tray without replacing its process, and reopens/rebuilds the viewer without changing the collector generation.
5. UI matrix: construct agent tray, menus, settings, live view, archive and chart labels under English and Russian. Verify accessibility text and long-string layout at minimum and working widths.
6. Formatting: cover English/Russian numbers, bytes, times, durations and plural counts (1, 2, 5, 21) without translating machine values.
7. Documentation: `README.md` contains no Cyrillic and describes English UI terms; contributor instructions describe one-directory language additions and parity validation.
8. Release gates: full `bash test.sh`, `bash dashboard/test.sh`, localization audit, clean package build, both-bundle resource checks, Gitleaks and independent review. Installation/publication remain separate approvals.

ED-step 6: fail old peer path and outer bundle wiring. Verify version, opt-in, combined login intent, approval/opt-out, tray, no extra service, nested signatures, architecture and DMG checks. Compile on host; exercise lifecycle only in macos-test.

ED-step 7: use test guest and synthetic archive only. Require one writer, reopen without duplicates, hot and cold settings, GUI exit, fresh samples with same generation, RAM page/row equality and unchanged CSV through coordinated update and rollback, separate real login and removal. No password prompts or BTM dump. Do not infer sensor accuracy, drag-over safety or disabled record count.

After monitor opt-out, reopen the outer app and require an archive-only viewer with no collector or socket. Close it and check both jobs and processes are absent. Verify the archived fixtures against the original CSV hashes before removing test copies. Check actual preference keys: an empty preferences domain may remain readable.

## Historical gates

ED-step 5: reject the fixed-label preview; verify SHA-256 over each packaged agent. Isolated A → B → identical A: cancel, opt in, check actual job path and peer, full history and process equality, new generation and tick, archive and cleanup. Stop on pending approval. Gatekeeper and login require separate tests.

ED-step 4: verify cold launch, repeated open without duplication, settings, Finder and exit. Require exact retained samples, another live tick and unchanged CSV.

ED-step 1: bash test.sh and bash dashboard/test.sh, tray cadence and peer attribution. ED-step 2: exercise real local sockets on isolated data, verify all samples and process rows across upgrade and compatibility rollback, CSV unchanged; reject invalid handoff. ED-step 3: bash packaging/build.sh with fresh output, verify images, signatures and secret scan. Real SMAppService approval is a separate gate.
