# Changelog

Versions are dates (`yyyy.MM.dd`). A second release on the same day gets `.2`, `.3` and so on.

## Unreleased

### Added
- **Find similar photos:** look-alike photos (resized, re-saved, rotated, lightly edited, burst shots) grouped by a 64-bit picture fingerprint, with a preview pane. HEIC works with Windows' HEIF extension.
- **Space map:** a zoomable treemap of a folder or drive.
- **Check File History backup:** compares a random sample of protected files with their newest File History copy, byte for byte.
- **Right-click menus** on drives, the cloud, the flow map, files and folders, jobs, log lines, the Backups widget, results windows, the space map and widget titles.
- **License:** MIT (`LICENSE`), included in the release zip.
- **Daily release task:** `build\register-daily-task.ps1` schedules `build\daily-release.ps1`, which releases and pushes only when there are new commits (`build.ps1 -SkipIfUnchanged`).
- **Flow map:** every drive drawn as a card, animated arrows for moves, copies, File History and online backup, a prospector riding each arrow, and seven arrangements.
- **Drive info card:** hover over a drive or the cloud for details; click to pin it.
- **Online backup menu** on the taskbar: 13 services, local detection, synced-folder watching, and "Link account" through each service's own sign-in page. No credentials are stored.
- **Backups widget:** File History read from Windows' own settings, and Backblaze upload status.
- **Alerts:** a tray notification when File History or Backblaze is overdue, or a drive drops below 5% free.
- **Tools:** find duplicate files, find space hogs, find empty folders, compare folders (check a backup) and a drive health report, with a results window offering Recycle Bin, CSV export and copy paths.
- **Widgets:** drag, resize, minimize to the taskbar, close; neighbours move aside; the layout is saved.
- **Job protocol:** any script can show its progress and file operations in the app.
- **Standalone exe** with its own icon, and `build.ps1 -Release` for daily versioned releases.
