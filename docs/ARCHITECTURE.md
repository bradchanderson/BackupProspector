# How Backup Prospector is built

## Layout of the repository

| Path | What it is |
|---|---|
| `src/BackupProspector.ps1` | The whole app: a WinForms UI written in Windows PowerShell 5.1, with small C# helpers compiled at startup through `Add-Type`. |
| `src/Host/Program.cs` | The `.exe` launcher. It runs the embedded script in-process, on an STA thread, with no console. |
| `src/Host/app.manifest` | Marks the exe as DPI-aware and running as the invoking user. |
| `build/build.ps1` | Builds `dist/BackupProspector.exe`. With `-Release` it also makes the daily zip, checksums, notes and git tag. |
| `run-dev.cmd` | Runs the app straight from `src/`, for testing changes without a build. |
| `docs/` | User guide, job protocol, this file. |

## Why PowerShell + WinForms

Every Windows 10 and 11 PC already has Windows PowerShell 5.1 and .NET Framework 4.x, so the exe needs no runtime and the download stays under 200 KB. The script also has direct access to everything the app reads:
- storage cmdlets: `Get-Volume`, `Get-PhysicalDisk`, `Get-StorageReliabilityCounter`;
- performance counters;
- the File History COM interface (`IFhConfigMgr`);
- the registry.

## Main parts of the script (in file order)

1. **Settings and drive discovery.** `settings.json` is read, then every volume with a letter is mapped to its physical disk (model, SSD or HDD, bus, health).
2. **Canvas and widget frame.** Each widget is a rounded, owner-drawn card. Widgets can be dragged, resized and snapped to the grid. `Resolve-Overlaps` pushes neighbouring widgets apart, working outwards from the one that moved.
3. **Taskbar.** Shows the online-backup button, pills for minimized widgets, and a clock.
4. **Online backup services.** A catalogue of 13 services. For each one it detects whether the app is installed or running, finds the synced folder from the registry or the app's config, and watches that folder with a `FileSystemWatcher`. The cloud node and its info card read from these.
5. **Widgets.** Files, current job, jobs, drives, backups, activity and live log.
6. **Updates.**
   - A 1-second timer reads performance counters and the new bytes in each watched log.
   - Every 10 seconds it reads free space.
   - Every 15 seconds it reads backup status:
     - File History: its config XML, plus catalog timestamps;
     - Backblaze: the XML reports under `C:\ProgramData\Backblaze\bzdata`.
7. **Flow map.** Node positions are fractions of the map's size. The presets are generated from the drives present. A 50 ms animation timer glides the nodes and moves the arrow balls and prospectors.
8. **Drive info card.** It's drawn last, on top of the flow map. Hovering hit-tests the node rectangles recorded while painting.
9. **Tools.** Each scan is a script run in its own `PowerShell` runspace (`BeginInvoke`), so the UI never blocks. Results come back as row hashtables and open in a shared results window. Recycling uses `SHFileOperation` with `FOF_ALLOWUNDO | FOF_WANTNUKEWARNING`. Photo fingerprints come from the C# class `BPImg`: Windows' imaging codecs (WPF) decode each photo at 32x32 (JPEG decodes at 1/8 scale), EXIF orientation is applied, and a 64-bit difference hash is grouped with union-find by Hamming distance. The space map is a squarified treemap laid out once per folder and window size.
10. **Menus**, then the themed tables and scrollbars (`OmList`, `OmScrollBar`), then test modes.

## Test modes (environment variables)

| Variable | Effect |
|---|---|
| `BP_SNAPSHOT=<png>` | Default layout; saves a screenshot after a few seconds, then exits. |
| `BP_SNAPMENU=<File\|View\|…\|cloud>` | With `BP_SNAPSHOT`: opens that menu first. |
| `BP_SNAPMENU=ctx:<letter>` | With `BP_SNAPSHOT`, opens that drive's right-click menu before the picture. |
| `BP_PIN=<letter\|CLOUD>` | Pins that node's info card. |
| `BP_SNAPPRESETS=<prefix>` | Saves one picture of the flow map per arrangement. |
| `BP_TOOLTEST=<prefix>` + `BP_TOOLARGS="tool\|folder[\|folder2];…"` | Runs Tools scans in turn (`dupes`, `similar`, `hogs`, `map`, `empty`, `junk`, `compare`, `health`, and `fhcheck|<sample size>`) and saves each results window and a row dump. |
| `BP_DRAWTEST=<png>` | Draws the prospector large at four points of a hop. |
| `BP_HOME=<folder>` | Uses another data folder, for example to test with fresh settings. |

## Building

```powershell
.\build\build.ps1             # dist\BackupProspector.exe, version yyyy.MM.dd-dev
.\build\build.ps1 -Release    # also BackupProspector-<version>.zip, .sha256.txt, -notes.md and tag v<version>
.\build\build.ps1 -Release -Push
.\build\build.ps1 -Release -Push -SkipIfUnchanged   # does nothing when HEAD is already a release
```

`build\register-daily-task.ps1 [-At 21:00]` registers a per-user scheduled task, "Backup Prospector daily release", that runs `build\daily-release.ps1`: the line above, logged to `build\out\daily-release.log`. It runs only while you are signed in (git pushes with your saved GitHub sign-in) and catches up at the next sign-in if a run was missed. Remove it with `Unregister-ScheduledTask -TaskName "Backup Prospector daily release"`.

The build uses the C# compiler that ships with .NET Framework (`csc.exe`), so no SDK is needed. The version is the date, and a second release on the same day becomes `yyyy.MM.dd.2`. The app's icon is drawn by the app's own `Draw-Prospector` function at 16, 32, 48 and 256 px.

## Principles

- **Read-only by default.** The only file actions are the Tools' "Send checked to Recycle Bin", after a confirmation, and they are logged.
- **No credentials.** Accounts are linked on each service's own sign-in page. The app never asks for, sees or stores a password or token.
- **No third-party logos in the repository.** Backblaze's logo is drawn from the user's own Backblaze install when one is present.
- **Nothing leaves the PC.** No telemetry and no network calls. Links only open in the user's browser when they click them.
