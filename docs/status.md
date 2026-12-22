# Energy Dashboard 0.8.0

## Release candidate

The user confirmed that the clean installation of the b157532 preview worked. REL-step 1 updates the package to 0.8.0 (build 80); the collector still reports its independent version 0.5.0. Next: REL-step 2, exact-commit CI and release asset verification. This does not certify Intel hardware, Apple notarization or system approval.

## Background monitoring controls

MON-steps 1–2: native warning and General switch implemented. The main window, preferences and menu share one consent dialog. Registration and live connectivity are distinct. An open-ended archive row no longer implies recording. No changes to the agent, registration policy or wire protocol.

MON-step 3: native controls passed against synthetic data in the macOS guest, including an isolated login service, consent/cancel, stop, disconnect/reconnect, language rebuild and hit tests. The guest Dashboard suites logged 180 PASS lines, including a real local socket test. Visual and full acceptance completed. The guest-only test copies of Live, Archive and Acceptance used isolated language defaults. Both language packs passed parity (231 keys). Local arm64, x86_64 and universal images passed build, SHA-256 and image verification. Independent review passed for the UI and localization changes. These guest tests did not exercise macOS approval.

## Localization status

Localization implementation is complete. Settings → General → Language discovers bundled RFC 5646 language packs, applies changes immediately, and persists the selection in shared preferences. English is the explicit first-run default and complete fallback regardless of the host language. The built-in English and Russian packs contain 231 matching keys and compatible placeholders.

Community languages are data-only: merge a complete `localization/<language>.lproj` pack and the normal build validates it, packages it into the outer agent and nested Dashboard bundles, and lists it in the selector. `.stringsdict` plural selection uses ICU rules, so a new language does not require Swift changes. Machine contracts remain unlocalized and the DMG background remains English.

Verification passed for the core and Dashboard suites, language-tag corpus, localization resource and validator gates, synthetic Romanian ICU plurals, dual-bundle community packaging, production DMG packaging, checksums, Gitleaks and independent review. Installation, tagging and release publication remain separate operations.

ED-step 6 local 0.6.0/60, agent 0.4.0. ED-step 7 only on macos-test. A/B failed launch constraints; C passed 5/5 prototype replacements and an updated login. Source archive in ed060.BJ6BJb. No host service experiments, production install, commit or publication.

Initial build: 197 core PASS lines, 150 GUI PASS lines in guest, three DMGs verified. Universal SHA-256 3fbe92616bca19ddb1c8046e371738bcf69ef6edb512b2d860950090db35daf9. Before consent: viewer alone. After consent: one writer and socket 0600, GUI reopens, settings open with and without existing viewer, eight synthetic CSVs stable.

ED-step 7, macos-test 27.3 (26C62): 0.6.0 → lab 0.6.1 → identical 0.6.0 retained 64 samples/3305 process rows and 68/3501 on return. Intervals to the first new tick were 11.37 s and 10.80 s. No re-registration. Real logout/login after rollback started 0.4.0 without a viewer; fresh generation grew from 3 to 4. A normal logout does not retain RAM. Receipts: up61.log, back60.log, login60.log.

Guest menu clicks: Open created one viewer window, the window close button exited the viewer while the same collector advanced from 43 to 45 samples. Settings then created two windows in one new viewer. Stop cleared both intents, removed the collector and socket, and left the archive readable. Reopening after opt-out did not restart collection. Receipts: tray-open.log, tray-closed.log, tray-settings.log, off.log, opted-out.log.

Guest cleanup: verified the private archive against the staged files and all eight CSV digests. The first preference check rejected a readable empty dictionary. Resumed from the verified archive; three preference dictionaries empty, no installed bundle, data directory, app job or process. Only retired.tgz and csv.sha remain in the private guest test cache. Receipts: retire-resume.log, retired-readback.log. Inactive BTM records not counted.

## Review correction, same local version

Both initial background packaging commands reported exit 1 despite completed checksum logs. The original guest GUI command exited 0. No cause established for the nonzero exits; all six original images passed separate checksum and image verification. Do not use dist1 as the corrected candidate.

Review deleg_f31277bc failed. Fixed three findings: separate unavailable startup state, a one-shot launch after returning from pending approval, and distinct login vs manual notifications for a running viewer. The additional review deleg_cfa027e3 was dispatched against the earlier tree; check its source hashes before applying conclusions.

Corrected dist2: foreground build exit 0, three verified DMGs, Universal SHA-256 1c11c4ae9543d4d156ddff172877d72671a5c7f85b105150966fbac76e50679e. 178 non-tray core + 21 tray and 153 GUI PASS lines; tray and GUI executed in macos-test. Transition tests use injected status, not a real System Settings prompt. Guest reinstall used a pre-seeded offeredAgent flag, explicit startup control and process shutdown. Checked archive-only reopen, active reopen/settings, RAM equality for 3/155 and 5/253 across upgrade and return, 8 CSVs, opt-out and cleanup. See fix-*.log. Private guest cache now contains retired.tgz, retired2.tgz and csv.sha. Real interactive login and GUI stop were checked on dist1, not repeated on dist2.

## Shared login correction (dist3 supersedes dist2)

Review deleg_cfa027e3 used older GUI sources but the same Startup.swift as dist2. Reproduced EPERM on the second choice during pending approval. The corrected policy stores both explicit choices without re-registering or granting permission. Verified both orders, cancellation, stale flags and unclaimed pending state with an injected registration (pending-red.log and pending-green.log). The hidden-login description now distinguishes the collector's icon from viewer-only login.

Foreground build exit 0. Three DMGs verified; Universal SHA-256 fb5ce8adff894dba7a38044444f5871fa66fc039230d22cf9e98062dc0e4c248. 180 non-tray core, 21 tray, 153 GUI PASS lines. In macos-test, real enabled-state transitions passed in both orders. Reopen, settings, controlled upgrade (1 sample/51 rows), rollback (3/152), opt-out with explicit stop, eight CSV digests and cleanup verified (final-*.log). Only the three private test archives and csv.sha remain in the guest test cache. No real pending-approval prompt or interactive logout was tested on dist3.

No authorization for deployment. The RAM relay was a lab controller, not an installer. Migration from 0.5.0, Finder overwrite of a running app, quarantined downloads and hardware sensors were not tested.

## Previous version

0.5.0 restored after fixed-label 0.5.1 failed to start its updated agent. ED-step 5 authorized for isolated builds only. No production install or publication.
