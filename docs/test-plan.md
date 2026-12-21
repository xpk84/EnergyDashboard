# Energy Dashboard 0.6.0

ED-step 6: fail old peer path and outer bundle wiring. Verify version, opt-in, combined login intent, approval/opt-out, tray, no extra service, nested signatures, architecture and DMG checks. Compile on host; exercise lifecycle only in macos-test.

ED-step 7: use test guest and synthetic archive only. Require one writer, reopen without duplicates, hot and cold settings, GUI exit, fresh samples with same generation, RAM page/row equality and unchanged CSV through coordinated update and rollback, separate real login and removal. No password prompts or BTM dump. Do not infer sensor accuracy, drag-over safety or disabled record count.

After monitor opt-out, reopen the outer app and require an archive-only viewer with no collector or socket. Close it and check both jobs and processes are absent. Verify the archived fixtures against the original CSV hashes before removing test copies. Check actual preference keys: an empty preferences domain may remain readable.

## Historical gates

ED-step 5: reject the fixed-label preview; verify SHA-256 over each packaged agent. Isolated A → B → identical A: cancel, opt in, check actual job path and peer, full history and process equality, new generation and tick, archive and cleanup. Stop on pending approval. Gatekeeper and login require separate tests.

ED-step 4: verify cold launch, repeated open without duplication, settings, Finder and exit. Require exact retained samples, another live tick and unchanged CSV.

ED-step 1: bash test.sh and bash dashboard/test.sh, tray cadence and peer attribution. ED-step 2: exercise real local sockets on isolated data, verify all samples and process rows across upgrade and compatibility rollback, CSV unchanged; reject invalid handoff. ED-step 3: bash packaging/build.sh with fresh output, verify images, signatures and secret scan. Real SMAppService approval is a separate gate.
