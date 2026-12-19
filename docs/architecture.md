# Data lifecycle

`IOKit / process sampler → EnergyAgent → in-memory ring → Unix socket → EnergyDashboard`

`EnergyAgent → session CSV → archive reader → comparison charts`

The signed bundle contains two executables. `SMAppService.agent` manages the background job separately from the dashboard login item. Registration is optional. The ring holds up to 8,640 samples and up to 60 process entries per sample (CPU and resident memory candidates). The client pages through snapshots and ranks 30 for display. Restarting the job clears the ring.

New data lives in `~/Library/Application Support/Energy Dashboard/`. Session retention defaults to 30 days. The GUI previews archive changes; the agent performs cleanup. Process rankings are not written to the session CSVs. The older standalone service uses a separate directory and must not run alongside this preview.
