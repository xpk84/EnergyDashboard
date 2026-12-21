# Changelog

## 0.6.0 — local preview

- Run EnergyDashboardAgent 0.4.0 as the main app and open the nested Dashboard viewer on demand.
- Share one optional macOS login item without treating a viewer preference as permission to collect data.
- Keep the menu icon and live history available after closing the viewer. No automatic migration from the old LaunchAgent.

## 0.4.0 — local preview

- Package the dashboard and opt-in per-user agent together for macOS 14+.
- Build Universal 2, Apple Silicon and Intel disk images with SHA-256 checksums.
- Store new sessions under Application Support. No legacy migration yet.

## 0.3.1

- Sort the top 30 via CPU and RAM headers. Separate live/history tabs from main navigation.

## 0.3.0

- Replace the browser UI with native AppKit charts and tables.
