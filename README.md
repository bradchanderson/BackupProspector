# Backup Prospector

<img src="docs/images/icon-256.png" width="96" align="right" alt="">

**See where your files live, check that your backups actually work, and clear out the clutter, all in one small Windows app.**

Most people only find out their backup was broken when they need it. Backup Prospector is a free, open-source dashboard for Windows 10 and 11 that keeps your backups in view:

- **See your storage.** Every drive on the PC appears on a live map, with animated arrows for files moving between drives and up to your online backup.
- **Trust your backups.** It reads File History and Backblaze directly and shows whether each backup is on, up to date and covering the right drives. It can also open a random sample of your File History copies and compare them byte for byte with the originals, so you know they will restore.
- **Reclaim space safely.** Built-in tools find duplicate files, similar photos, space hogs, empty folders and junk files. Nothing is removed without your confirmation, and removed files go to the Recycle Bin.

It's a single portable `.exe` with nothing to install: it runs on the PowerShell that ships with Windows. It never asks for or stores passwords or tokens. MIT licensed.

### [⬇ Download the latest release](https://github.com/bradchanderson/BackupProspector/releases/latest)

Get `BackupProspector-<version>.zip` from the release page, unzip it and run `BackupProspector.exe`.

## What it does

- **Flow map:** every drive on the PC drawn as a card (SSD or HDD, free space, live read/write speed). Animated arrows show files moving between drives and up to your online backup, with a small prospector riding each one. There are seven arrangements to choose from: Grid, Circle, Line, Star, Tiers, Zigzag and Arc.
- **Drive info card:** hover over a drive for its model, capacity, health, temperature and wear (when run as administrator), current and peak speeds, and which backups cover it. Click to pin the card.
- **Backups at a glance:**
  - **File History**, read from Windows' own settings: whether it's on, its target drive, the folders it protects, and its last activity. It warns you when a backup is overdue.
  - **Backblaze**, when installed: how much is uploaded and left, upload speed, the current file, and how much is left per drive.
- **Online backup menu** (taskbar):
  - Pick the service shown on the flow map from 13 common ones (Backblaze, IDrive, Carbonite, CrashPlan, Acronis, OneDrive, Google Drive, Dropbox, iCloud Drive, pCloud, Box, MEGA, Sync.com).
  - Backup Prospector detects each service's app on this PC and watches its synced folder for changes.
  - "Link account" opens the service's own sign-in page. **Backup Prospector never asks for or stores passwords or tokens.**
- **Widgets:** a file browser, live activity per drive, a live file-operations log, current and recent jobs, and drive space. You can drag, resize, minimize to the taskbar or close each one. Neighbouring widgets move aside to keep their spacing.

## Tools

- **Find duplicate files**: compares by contents (SHA-256), keeps the oldest copy, and won't let you recycle every copy.
- **Find similar photos**: resized, re-saved, rotated and lightly edited copies (and burst shots), with a photo preview. Reads HEIC when Windows' HEIF extension is installed.
- **Find space hogs**: the biggest folders and files under a folder or a whole drive.
- **Space map**: a folder or drive drawn as boxes sized by the space each folder and big file uses. Click to zoom in.
- **Find empty folders**.
- **Find junk files**: leftover temporary files, thumbnail caches and Mac metadata, broken shortcuts, unfinished downloads, empty files, and file names Windows struggles with. Only clear leftovers are checked for you.
- **Compare folders**: is my backup complete? Shows files missing, different, changed, or only in the backup.
- **Check File History backup**: compares a random sample of protected files with their newest File History copy, byte for byte, to show the backup really holds usable copies.
- **Drive health report**: Windows' health status, plus temperature, wear and error counts when run as administrator.

Scans run in the background. Results can be exported to CSV, or sent to the Recycle Bin after a confirmation.

**Right-click** drives, the cloud, folders, files, jobs, log lines, the Backups widget, results and widget titles for the actions that fit each one.

## Get it

Download `BackupProspector-<version>.zip` from the [latest release](https://github.com/bradchanderson/BackupProspector/releases/latest), unzip it and run `BackupProspector.exe`. It needs Windows 10 or 11 and nothing else: it runs on the Windows PowerShell 5.1 built into Windows.

Or run it from source with `run-dev.cmd`, or:

```powershell
powershell -NoProfile -STA -ExecutionPolicy Bypass -File src\BackupProspector.ps1
```

## Build

```powershell
.\build\build.ps1             # dist\BackupProspector.exe
.\build\build.ps1 -Release    # daily release: versioned zip, SHA-256, notes, git tag v<yyyy.MM.dd>
.\build\register-daily-task.ps1 -At 21:00   # optional: a daily task that releases and pushes when there are new commits
```

No SDK is needed; the build uses the C# compiler that ships with Windows' .NET Framework.

## Documentation

- [User guide](docs/USER_GUIDE.md): every widget, the menus, tools, settings and troubleshooting.
- [Job protocol](docs/JOB_PROTOCOL.md): show your own scripts' progress and file moves in the app.
- [Architecture](docs/ARCHITECTURE.md): how it's built, test modes, build and release.
- [Changelog](CHANGELOG.md)

## Privacy

Everything stays on your PC. Backup Prospector reads local status files and Windows performance counters. It sends nothing anywhere and contains no other company's logos: Backblaze's logo is drawn from your own Backblaze install when one is present.


## License

[MIT](LICENSE). Backblaze and the other service names are trademarks of their owners.
