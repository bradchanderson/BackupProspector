# Showing your own scripts in Backup Prospector

Any script, in any language, can show its progress in the **Current job** and **Jobs** widgets. It can also show the files it moves in **Live file operations** and as arrows on the flow map. It does this by writing two kinds of plain text file. Backup Prospector only reads them.

## 1. Progress files

Write a file named `<job-name>-progress.txt` into one of the `jobFolders` listed in `settings.json`. The default job folder is `%LOCALAPPDATA%\BackupProspector\jobs`. Overwrite the file as the job runs. The first line is the status:

| Content | Meaning |
|---|---|
| `1234/5000 copying photos` | In progress: 1,234 of 5,000 done, followed by any message. |
| `0/1 scanning…` | Started, but the total isn't known yet. |
| `DONE copied 5,000 files` | Finished, followed by any message. |

**Current job** shows the most recently updated progress file. **Jobs** lists all of them.

PowerShell example:

```powershell
$prog = "$env:LOCALAPPDATA\BackupProspector\jobs\photo-copy-progress.txt"
$files = Get-ChildItem D:\Photos -File -Recurse; $i = 0
foreach ($f in $files) {
  Copy-Item $f.FullName E:\PhotoBackup\ ; $i++
  if ($i % 50 -eq 0) { Set-Content $prog "$i/$($files.Count) copying photos" }
}
Set-Content $prog "DONE copied $i photos"
```

## 2. Operation logs

Add your log file's full path to `logFiles` in `settings.json`. Append one line per operation, with three **tab-separated** fields:

```
action<TAB>from<TAB>to
```

- `action` is free text. Lines whose action contains `move`, `copy` or `restore`, and whose `from` and `to` are on different drives, draw an arrow on the flow map: green for copies, blue for moves. Every line appears in **Live file operations**.
- A first line reading `action`, `act` or `status` is treated as a header and skipped.
- Only lines added while the app is open draw arrows. Older lines are listed but not animated.

```powershell
Add-Content D:\my-scripts\moves.tsv ("move`t{0}`t{1}" -f 'D:\Downloads\a.jpg', 'F:\Archive\a.jpg')
```

## Notes

- The app reads only the new bytes in each log, so logs can grow large.
- Write progress files whole (`Set-Content` / `WriteAllText`) rather than appending.
- Backup Prospector's own scans use this same protocol, so the Tools menu is an example of it.
