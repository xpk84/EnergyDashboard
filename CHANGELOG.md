# Changelog

## 0.8.0

- Switch between English and Russian in Settings → General → Language without restarting the collector. Fresh installations start in English.
- Add a community translation as a language pack. The build validates and includes it in both apps without Swift changes.
- When monitoring is off, every view explains why data is not being recorded and offers **Enable monitoring**.
- Manage background monitoring separately from **Launch Dashboard at login**. General shows agent connectivity and pending macOS approval.
- Live no longer waits indefinitely when monitoring is off. An unfinished CSV alone no longer indicates active recording.

## 0.7.2

- Keep sessions shorter than 60 monotonic seconds in memory only. Publish eligible sessions using crash-safe CSV staging.
- Support in-memory history transfer during coordinated upgrades.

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
