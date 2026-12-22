# Energy Dashboard 0.8.0

## Release 0.8.0

- [x] REL-step 1: retain the accepted application code, update bundle metadata to 0.8.0/80 and document both languages.
- [~] REL-step 2: require green CI for the exact release commit, verify all three images and publish those same files with SHA256SUMS. Stop on any mismatch. No local upgrade.

## Background monitoring controls

- [x] MON-step 1: a localized, actionable warning in every mode when monitoring is off. Distinguish missing connectivity from opt-out.
- [x] MON-step 2: independent monitoring toggle and live agent status in General. Reuse the consent, approval and stop paths; do not change viewer login intent.
- [x] MON-step 3: exercise the native controls with isolated fixtures and verify distribution builds. Stop on misleading state, clipping, consent or lifecycle regressions. Installation and publication are separate.

## Localization milestone (0.8.0)

LOC-step 1 [x]: introduce repository-owned language packs with English as the explicit default and Russian as the first translation. The runtime must discover every bundled `*.lproj` directory, so a community pull request can add a complete `localization/<language>.lproj/` pack without Swift or build-script changes.

LOC-step 2 [x]: expose a Language selector in Settings. Persist the choice in the shared Energy Dashboard preferences, update the agent menu without stopping the collector, and rebuild/reopen the viewer without losing agent RAM history. Missing keys and unsupported saved languages fall back to English.

LOC-step 3 [x]: move every user-facing agent and Dashboard string, accessibility label, tooltip, alert, chart label and formatter template into the packs. Keep protocol values, CSV fields, bundle identifiers, socket names and CLI switches stable.

LOC-step 4 [x]: package all discovered language packs into both the outer agent bundle and nested Dashboard bundle, validate key/placeholder parity in CI, rewrite `README.md` entirely in English and document how contributors add a language.

Definition of done: English is shown on a fresh install regardless of the macOS language; English and Russian are selectable; a fixture third language is discovered and packaged without source changes; both bundles contain the same validated packs; full core/UI/package tests and Gitleaks pass. No installation, push or release is authorized by this milestone.

ED-step 6 [x]: agent as main app, viewer as Contents/Helpers/Dashboard.app. One opt-in mainApp registration; independent GUI-at-login choice. No LaunchAgent labels.

ED-step 7 [x]: guest-only distribution lifecycle, coordinated upgrade/rollback, login, opt-out and cleanup. Not a deployment or publication gate. Stop on consent, custody or identity failure.

## Historical experiments (step 5 superseded)

ED-step 5: bind the community job label to the signed helper, keep the plist filename stable. Rehearse coordinated unregister, replacement and explicit registration in isolation only. No Finder overwrite, production install or publication.

0.5.1 ED-step 4: forward Finder reopen and menu actions to one exact viewer. Verify the signed upgrade and rollback before switching services.

ED-step 1: Move the approved menu to EnergyDashboardAgent, exit the viewer on close. ED-step 2: transfer bounded live pages in RAM and preserve CSV; separately rehearse downgrade. ED-step 3: verify packages before any authorized deployment. Stop on lost samples or failed signatures.
