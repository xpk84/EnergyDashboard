# Energy Dashboard

[Russian documentation](README.ru.md) · [Build and verification](CONTRIBUTING.md) · [Add a translation](LOCALIZATION.md) · [Release notes](CHANGELOG.md) · [Privacy](SECURITY.md) · [MIT License](LICENSE)

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-252930) ![Apple Silicon and Intel](https://img.shields.io/badge/build-Universal_2-1364A3) ![Version 0.8.0](https://img.shields.io/badge/release-0.8.0-1364A3)

**What was running when your MacBook started drawing more power?** Pick a point in the last 24 hours to inspect power, temperature, and the busiest processes at that moment. CPU and resident memory indicate activity; they do not represent watts per process.

![Energy Balance → Now: power and temperature charts alongside processes ranked by CPU usage](docs/screenshots/en-energy-balance.png)

<details>
<summary>View Discharge and Charge screenshots</summary>

### Discharge

![Discharge: battery level, power draw, temperature, and recorded sessions](docs/screenshots/en-discharge.png)

### Charge

![Charge: battery level, charging power, temperature, and charging speed by percentage range](docs/screenshots/en-charge.png)

</details>

_All screenshots use simulated data._

Energy Dashboard compares discharge and charge sessions, explores the last 24 hours of live telemetry, and reads the local CSV archive. Two-finger scrolling pans a chart, pinch gestures change its scale, and selecting CPU or RAM ranks the top 30 processes at the chosen moment. Available sensor readings depend on the Mac model.

## Languages

The interface starts in English on every fresh installation. Open **Settings → General → Language** to switch languages immediately. English and Russian are included. A missing or incomplete selected translation falls back to English.

Language packs are ordinary files under [`localization/`](localization/). Community translations can be added in a pull request without modifying Swift source or packaging scripts; see [LOCALIZATION.md](LOCALIZATION.md).

## Install 0.8.0

Energy Dashboard requires macOS 14 or newer. The release is ad-hoc signed, not Apple-notarized, so Gatekeeper may block a downloaded build. Do not disable macOS security.

1. Download `EnergyDashboard-0.8.0.dmg` from [Releases](https://github.com/xpk84/EnergyDashboard/releases/tag/v0.8.0) for a Universal 2 build, or the smaller architecture-specific image.
2. Verify it against the published `SHA256SUMS` file.
3. Open the image, drag **Energy Dashboard** to **Applications**, eject the image, and launch the installed copy.
4. Choose **Enable** to allow background monitoring, or **Cancel** to use the archive-only viewer. You can change this later through **Settings → General → Background Monitoring** or the **Background Monitoring…** menu item. macOS may require approval in System Settings → General → Login Items.

When monitoring is off, **Enable monitoring** opens the same consent dialog in every view. The switch is independent of **Launch Dashboard at login**. The status below it reflects the live connection: a disconnected agent is not proof that recording stopped. An unfinished CSV has no closing event; it does not prove that the agent is running.

Do not replace the application while its collector is running. Preserving live RAM history during an upgrade requires a coordinated handoff rather than a Finder overwrite.

## Use the dashboard

- **Discharge / Charge** compares recorded battery sessions, including periods when the display was off.
- **Energy Balance → Now** shows live power, temperature, and process snapshots. Process names, CPU, and RAM stay only in memory for up to 24 hours.
- **History** reads local power-session CSV files. A session is published only after 60 monotonic seconds; shorter sessions remain in RAM and are discarded without creating a file.
- **Settings** controls the interface language, login behavior, remembered chart scale, and CSV retention.

The native Swift/AppKit viewer talks to a per-user Swift/C agent through a local Unix socket. The agent samples every 10 seconds, even when the viewer window is closed. No network server is required. See the [architecture and data lifecycle](docs/architecture.md).

## Remove

Disable **Launch Dashboard at login** in Settings, stop the agent through **Background Monitoring… → Stop**, quit Energy Dashboard from the menu bar, and move the application to Trash. The archive at `~/Library/Application Support/Energy Dashboard/` remains on disk; back up any CSV sessions you need before deleting it separately.
