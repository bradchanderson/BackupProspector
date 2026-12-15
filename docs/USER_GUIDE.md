# Backup Prospector user guide

Backup Prospector is a live dashboard for the drives in your PC and the backups that protect them. It **only reads** what's on your PC. Files change only when you pick a Tools action and confirm it, and even then they go to the Recycle Bin.

- [Getting started](#getting-started)
- [The window](#the-window)
- [Flow map](#flow-map)
- [Online backup menu](#online-backup-menu)
- [Backups widget and alerts](#backups-widget-and-alerts)
- [Tools](#tools)
- [Right-click menus](#right-click-menus)
- [Settings and files](#settings-and-files)
- [Keyboard shortcuts](#keyboard-shortcuts)
- [Troubleshooting](#troubleshooting)

## Getting started

1. Download `BackupProspector-<version>.zip`, unzip it anywhere, and run `BackupProspector.exe`. No installation is needed.
2. The first time it starts, it:
   - finds every drive with a letter;
   - reads Windows File History's settings;
   - looks for online backup apps (Backblaze, OneDrive, Dropbox and others).
3. Optional: right-click the exe and choose **Run as administrator** to also see drive temperature, wear and error counts. Windows only shares those with administrators.

Requires Windows 10 or 11. It uses Windows PowerShell 5.1, which is part of Windows, so there's nothing else to install.

## The window

The window is made of **widgets**:

| Widget | Shows |
|---|---|
| Files | A folder tree and file list. **Open in Explorer** and **Copy paths** work on what you select. |
| Flow map | Drives and the cloud, with animated arrows for files on the move. |
| Current job | The progress of the most recently updated job: a Tools scan, or one of your own scripts. |
| Jobs | Every job, with its progress and when it last updated. |
| Backups | File History and Backblaze status, with freshness bars. |
| Activity | Read/write speed and how busy each drive is, plus network traffic, with 3-minute graphs. |
| Drives | Free space per drive. |
| Live file operations | New lines from the logs you watch: moves, copies, deletes and recycles. |

How to arrange them:
- **Move** a widget by dragging its title bar.
- **Resize** it from the corner mark at the bottom right. Neighbouring widgets slide out of the way and keep their spacing.
- The buttons in each title bar **minimize** the widget to the taskbar (click its pill to restore it) or **close** it (bring it back from the **Widgets** menu).
- The layout is saved when you quit. **File → Save layout as…** keeps extra layouts.

## Flow map

- **Drive cards:**
  - A platter icon means a hard drive; a chip means an SSD.
  - The bar shows space used. It turns orange above 75% and red above 90%.
  - The light in the corner glows when the drive is busy.
- **Hover** over a card for the **drive info card**:
  - model, file system, capacity, health;
  - sensors (when run as administrator);
  - current and peak speeds, and totals since the app was opened;
  - which backups cover the drive;
  - a busy graph for the last 3 minutes.
  
  **Click** to pin the card; click again to close it.
- **Arrows:**

  | Colour | Means |
  |---|---|
  | Blue | Files being moved |
  | Green | Files being copied |
  | Purple | File History backing up |
  | The service's own colour | Uploading to an online backup, or a cloud drive syncing |

  A small prospector rides each active arrow.
- **Arrangements:** Grid, Circle, Line, Star, Tiers, Zigzag and Arc are under the map, and also under **View → Flow map arrangement**.

## Online backup menu

The button at the left of the taskbar shows the online backup on the flow map and its state, for example "Backblaze - uploading". Click it to see:

- **Backup services:** Backblaze, IDrive, Carbonite, CrashPlan, Acronis True Image.
- **Cloud drives:** OneDrive, Google Drive, Dropbox, iCloud Drive, pCloud, Box, MEGA, Sync.com.

Each entry shows whether its app is installed or running. Its submenu has:

| Item | What it does |
|---|---|
| Show on the flow map | Makes this service the cloud on the map. |
| Monitor | Watches the service's app and synced folder. Every monitored service is listed on the cloud's info card. |
| Link account | Opens the service's own sign-in page in your browser. **Backup Prospector never asks for, sees or stores your password.** Signing in happens on the service's site and in its own app. |
| Choose / Open synced folder | For cloud drives: the folder the app keeps in sync, found automatically when possible. |
| Get the app | For services that aren't installed: opens the service's download page. |

Backblaze gives the most detail (amount left, speed, the current file, per-drive totals) because its app writes status files on your PC. For the other services, Backup Prospector watches the app process and changes in the synced folder.

## Backups widget and alerts

- **File History:**
  - whether it's on, and its target drive;
  - how often it runs and how many folders it protects;
  - its last activity.
  
  The bar empties as the last backup gets older. It's red once the alert limit passes (48 hours by default).
- **Backblaze:** the percentage uploaded, the amount left, and the file uploading now.
- **Alerts:** the app shows a tray notification when:
  - File History hasn't backed up within the limit;
  - Backblaze stops checking in;
  - a drive drops below 5% free.
  
  **Tools → Check backups now** lists the current alerts.

## Tools

Scans run in the background, so the window stays usable. Progress appears in **Current job**. Results open in their own window, with these actions:
- **Open location**, **Copy paths**, **Export CSV**.
- **Send checked to Recycle Bin.** It asks once first. Windows asks again before deleting anything permanently because it's too big for the Recycle Bin. Each recycled item is logged in `operations.tsv`.

| Tool | What it finds |
|---|---|
| Find duplicate files | Files with identical contents. They're grouped by size, then compared by the SHA-256 of the first 64 KB, then of the whole file. The oldest copy in each group is kept unchecked, and you can't recycle every copy of a file. |
| Find similar photos | Look-alike photos: resized, re-saved, rotated or lightly edited copies, and (on "loosely similar") burst shots. Each photo gets a 64-bit fingerprint of its shape and shading; photos whose fingerprints differ in few bits are grouped. The photo with the most pixels in each group is marked keep, nothing is checked for you, and a preview shows the selected photo. JPEG, PNG, GIF, BMP, TIFF, plus HEIC and WebP when Windows has their extensions. |
| Find space hogs | The 40 biggest folders and the 300 biggest files under a folder or a whole drive. |
| Space map | A folder or drive drawn as boxes, each sized by the space it uses, with each folder's contents nested inside it. Files of 50 MB or more get their own box. Click a folder to zoom in; **Up** or Backspace goes back; right-click for actions. |
| Find empty folders | Folders with no files at all, including folders that only contain empty folders. |
| Find junk files | Leftovers grouped by kind. **Checked for you:** thumbnail caches and Mac metadata (`Thumbs.db`, `.DS_Store`, `._` files), temporary files and crash dumps older than a week, Office lock files (`~$`) older than a day, and shortcuts whose target no longer exists (shortcuts to a drive that isn't connected are left alone). **Listed unchecked:** unfinished downloads (`.part`, `.crdownload`, `.!qB` ...) and empty files, since they may still be in use. **Report only:** names ending in a space or dot, names with characters Windows can't show, and paths of 260 characters or more. `.git` folders and the Recycle Bin are skipped. Shortcut: Ctrl+Shift+J. |
| Compare folders | Checks a backup against its original: files missing from the backup, different sizes, changed since the backup, and files only in the backup. |
| Check File History backup | Picks files at random from everything File History protects (200 by default) and compares each with its newest copy on the backup drive, byte for byte (SHA-256). Results: matches, changed since its last copy, not backed up yet, missing, does not match, or could not be read. It also finds copies File History moved to its long-path folder (`$OF`). |
| Drive health report | The health Windows reports for each physical drive, plus temperature, wear, hours powered on and uncorrected errors (as administrator). |

## Right-click menus

Most things on screen have a right-click menu:

| Where | Actions |
|---|---|
| A drive (flow map or Drives widget) | Open in Explorer, pin the info card, copy drive details, run any tool on the drive, drive health, check the File History backup, Properties |
| The cloud (flow map) | Pin the info card, open the synced folder, open the service's sign-in page, the online backup menu |
| Empty space on the flow map | Arrangement, animation, prospector, save a picture of the map |
| A folder or file (Files widget, results, space map) | Open, show in Explorer, copy path, run any tool on a folder, Properties |
| A job | Show or open its progress file, copy its status, cancel a running tool |
| A live log line | Show the "From" or "To" file in Explorer, copy rows, open the log file, clear the view |
| The Backups widget | Check backups now, check the File History backup, File History settings, open the backup folder, open Backblaze |
| A widget's title bar | Minimize, close, show all widgets, reset layout |

## Settings and files

Everything is kept in `%LOCALAPPDATA%\BackupProspector`. Set the `BP_HOME` environment variable to use another folder.

| File | Purpose |
|---|---|
| `settings.json` | Job folders and logs to watch, alert limits, online backup choices. Edit it with **File → Edit settings**. |
| `layout.json` | Widget positions and sizes, and which widgets are shown, minimized or closed. |
| `flowpreset.txt` | The flow map arrangement. |
| `operations.tsv` | Log of actions taken in the app: scans, recycles, account links. |
| `jobs\` | Progress files from Tools scans. Your own scripts can write here too. |
| `reports\` | The default folder for CSV exports. |

`settings.json` keys:

```json
{
  "jobFolders": ["C:\\Users\\you\\AppData\\Local\\BackupProspector\\jobs", "D:\\my-scripts"],
  "logFiles": ["C:\\Users\\you\\AppData\\Local\\BackupProspector\\operations.tsv", "D:\\my-scripts\\moves.tsv"],
  "alertFileHistoryHours": 48,
  "alertBackblazeHours": 48,
  "primaryCloud": "backblaze",
  "onlineBackups": { "backblaze": { "monitor": true, "folder": "", "linkedOn": "" } }
}
```

To show your own scripts' progress and file moves in the app, see [JOB_PROTOCOL.md](JOB_PROTOCOL.md).

## Keyboard shortcuts

| Keys | Action |
|---|---|
| F1 | Quick guide |
| F5 | Refresh now |
| F11 | Full screen |
| Ctrl+Space | Pause / resume updates |
| Ctrl+T | Always on top |
| Ctrl+G / Ctrl+L / Ctrl+R | Show grid / lock layout / reset layout |
| Ctrl+1 … Ctrl+8 | Show or hide a widget |
| Ctrl+Shift+A / Ctrl+Shift+M | Show all / minimize all widgets |
| Ctrl+Shift+D / Ctrl+Shift+I | Find duplicates / find similar photos |
| Ctrl+Shift+H / Ctrl+Shift+S | Find space hogs / space map |
| Ctrl+Shift+J | Find junk files |
| Ctrl+O | Open the Backup Prospector folder |
| Ctrl+E | Open the selection in Explorer |
| Ctrl+S | Export the live log |
| Ctrl+P | Save a picture of the window |

## Troubleshooting

- **"Sensors: run as administrator"**: Windows only shares drive temperature and wear with administrators. Right-click the exe and choose **Run as administrator**.
- **An antivirus warns about the exe**: the exe is a small unsigned launcher that runs a PowerShell script, and some antivirus tools are cautious about those. The script is in `src\` on the project site, so you can read exactly what it does, or run it from source with `run-dev.cmd`.
- **A cloud drive shows "not installed"** but you use it: use **Choose synced folder…** in its submenu, then **Monitor**.
- **File History shows "Not set up"**: turn it on in Settings → Update & Security → Backup.
