# Energy Dashboard

[Русский](README.ru.md) · [Build & verification](CONTRIBUTING.md) · [Release notes](CHANGELOG.md) · [Privacy](SECURITY.md) · [MIT License](LICENSE)

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-252930) ![Apple Silicon and Intel](https://img.shields.io/badge/build-Universal_2-1364A3) ![Preview](https://img.shields.io/badge/0.6.0-preview-B7610C)

**What was running when your MacBook started drawing more power?** Pick a point in the last 24 hours to see power, temperature and the busiest processes at that moment. CPU and resident memory show activity, not watts per process.

![Energy balance with the CPU leaderboard](docs/screenshots/2.png)

| Discharge | Charge | Session history |
| --- | --- | --- |
| ![Discharge](docs/screenshots/0.png) | ![Charge](docs/screenshots/1.png) | ![History](docs/screenshots/3.png) |

Screenshots use synthetic data. The interface is currently in Russian.

### Try the preview

For a **fresh macOS 14+ account** only. The standalone collector from earlier builds is not migrated. Do not replace an existing installation. This preview is ad-hoc signed, not notarized. Gatekeeper may block downloaded builds. Prefer a local build; do not disable system security.

1. [Build the images](CONTRIBUTING.md). Choose `EnergyDashboard-0.6.0.dmg` for Universal 2, or a smaller `-arm64` or `-x86_64` image. Intel hardware and sensors still need validation.
2. Open the image, drag **Energy Dashboard** to **Applications**, eject the image and launch the copy.
3. Choose **Включить** to allow background monitoring, or **Отмена** to decline. Revisit **Фоновый мониторинг…** from the viewer's application menu. macOS may require approval in System Settings → General → Login Items.

Closing the window exits the viewer. EnergyDashboardAgent owns the menu bar icon and can reopen the dashboard or its settings. Monitoring and opening the window at login are independent choices sharing one macOS login item. Monitoring alone starts without a window. This is not a crash restart service. Do not drag a new build over a running collector: retaining live history requires a coordinated RAM transfer, not included in the DMG.

### Reading the graphs

- **Разряд / Заряд** — compare battery sessions, including periods when the display was off.
- **Энергобаланс → Сейчас** — pan with two fingers, pinch to zoom, click a point to pin it. Click CPU or RAM to rank the top 30; click again to reverse the same set.
- **История** — inspect recorded power sessions. Process snapshots stay in RAM and do not appear in the CSV archive.

The native Swift/AppKit client talks to a per-user Swift/C agent via a local Unix socket. The agent samples every 10 seconds, even with the window closed. Hardware-dependent readings may be absent. [Data lifecycle](docs/architecture.md).

### Remove

Disable app login in **Настройки**, stop the agent via **Фоновый мониторинг… → Остановить** (or cancel pending registration), then quit from the menu bar and move the app to Trash. Keep `~/Library/Application Support/Energy Dashboard/` for the archive, or delete it separately after backing up any sessions you need.
