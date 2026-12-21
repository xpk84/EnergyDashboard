# Energy Dashboard 0.6.0

ED-step 6 [x]: agent as main app, viewer as Contents/Helpers/Dashboard.app. One opt-in mainApp registration; independent GUI-at-login choice. No LaunchAgent labels.

ED-step 7 [x]: guest-only distribution lifecycle, coordinated upgrade/rollback, login, opt-out and cleanup. Not a deployment or publication gate. Stop on consent, custody or identity failure.

## Historical experiments (step 5 superseded)

ED-step 5: bind the community job label to the signed helper, keep the plist filename stable. Rehearse coordinated unregister, replacement and explicit registration in isolation only. No Finder overwrite, production install or publication.

0.5.1 ED-step 4: forward Finder reopen and menu actions to one exact viewer. Verify the signed upgrade and rollback before switching services.

ED-step 1: Move the approved menu to EnergyDashboardAgent, exit the viewer on close. ED-step 2: transfer bounded live pages in RAM and preserve CSV; separately rehearse downgrade. ED-step 3: verify packages before any authorized deployment. Stop on lost samples or failed signatures.
