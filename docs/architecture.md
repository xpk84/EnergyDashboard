# Data lifecycle

`IOKit / process sampler → EnergyDashboardAgent → in-memory ring → Unix socket → EnergyDashboard`

`EnergyDashboardAgent → session CSV → archive reader → comparison charts`

Only the registered collector owns the status item. Closing the dashboard terminates the viewer, not the collector. A coordinated upgrade uses a private, temporary UNIX socket to copy live samples between generations in memory. An ordinary restart does not restore live history.

The main executable is `EnergyDashboardAgent`. The viewer lives in `Contents/Helpers/Dashboard.app` with a separate `.viewer` identifier and reads the original preferences suite. Only the outer app controls `SMAppService.mainApp`; the viewer invokes that executable for typed startup operations, not via the read-only telemetry socket. Monitoring and viewer launch are independent choices in `.startup.json`. An enabled system registration is necessary but not sufficient to start collection. With neither choice enabled, a manual open only launches the viewer. No embedded LaunchAgent, LoginItem helper, rotating label or KeepAlive is used.

While macOS approval is pending, a second explicit choice can join an existing local opt-in without registering again. Neither choice can run at login until approval. Clearing one keeps the other; clearing the last unregisters the item. Hidden viewer-only login exits without creating a menu icon.

The ring holds up to 8,640 samples and up to 60 process entries per sample (CPU and resident memory candidates). The client pages through snapshots and ranks 30 for display. Migration from the earlier LaunchAgent requires a separate coordinated procedure; never overwrite a registered or running installation.

New data lives in `~/Library/Application Support/Energy Dashboard/`. Session retention defaults to 30 days. The GUI previews archive changes; the agent performs cleanup. Process rankings are not written to the session CSVs. The older standalone service uses a separate directory and must not run alongside this preview.
