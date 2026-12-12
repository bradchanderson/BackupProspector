<#
.SYNOPSIS
  Builds dist\BackupProspector.exe from src\. With -Release it also makes the daily release: a versioned zip,
  SHA-256 checksums, release notes from git, and a git tag. Nothing is pushed unless -Push is given.
.EXAMPLE
  .\build\build.ps1              # dev build: dist\BackupProspector.exe, version yyyy.MM.dd-dev
.EXAMPLE
  .\build\build.ps1 -Release     # daily release: dist\BackupProspector-<version>.zip + tag v<version>
.EXAMPLE
  .\build\build.ps1 -Release -Push   # ...and push the commit and tag to GitHub
.EXAMPLE
  .\build\build.ps1 -Release -Push -SkipIfUnchanged   # what the daily task runs: no release when HEAD is already released
#>
param([switch]$Release, [switch]$Push, [switch]$SkipIfUnchanged)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent; $out = Join-Path $PSScriptRoot 'out'; $dist = Join-Path $repo 'dist'
New-Item -ItemType Directory $out, $dist -Force | Out-Null
Add-Type -AssemblyName System.Drawing
$csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
if (-not (Test-Path $csc)) { $csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe' }
$sma = [PSObject].Assembly.Location   # System.Management.Automation.dll of Windows PowerShell 5.1
function Git { & git.exe -C $repo @args }

# ---- version: one release a day (yyyy.MM.dd); a second release the same day gets .2, .3, ...
$date = Get-Date -Format 'yyyy.MM.dd'; $version = $date
if ($Release) {
  if (Git status --porcelain) { throw 'Commit your changes first: a release is built from a clean, committed tree.' }
  if ($SkipIfUnchanged -and (Git tag --points-at HEAD -l 'v*')) { Write-Host "No new commits since release $(Git tag --points-at HEAD -l 'v*' | Select-Object -First 1): nothing to release."; return }
  $n = 1; while (Git tag -l "v$version") { $n++; $version = "$date.$n" }
} else { $version = "$date-dev" }
$num = ($date.Split('.') | ForEach-Object { [int]$_ }) + @($(if ($version -match '^\d+\.\d+\.\d+\.(\d+)') { [int]$Matches[1] } else { 0 }))
$asmVer = $num -join '.'
Write-Host "Building Backup Prospector $version"

# ---- stamp the version into a copy of the script
$src = Get-Content (Join-Path $repo 'src\BackupProspector.ps1') -Raw
if ($src -notmatch "\`$script:Version = '0\.0\.0-dev'") { throw 'Version line not found in src\BackupProspector.ps1' }
$stamped = $src.Replace("`$script:Version = '0.0.0-dev'", "`$script:Version = '$version'")
$ps1 = Join-Path $out 'BackupProspector.ps1'; [IO.File]::WriteAllText($ps1, $stamped, (New-Object Text.UTF8Encoding($true)))
$e = $null; [void][Management.Automation.Language.Parser]::ParseInput($stamped, [ref]$null, [ref]$e); if ($e.Count) { throw "The script has $($e.Count) parse error(s): $($e[0].Message)" }

# ---- icon: the app's own prospector on a dark rounded tile (16, 32, 48, 256 px), rebuilt when the script changes
$ico = Join-Path $out 'BackupProspector.ico'
if (-not (Test-Path $ico) -or (Get-Item $ico).LastWriteTime -lt (Get-Item (Join-Path $repo 'src\BackupProspector.ps1')).LastWriteTime) {
  $ast = [Management.Automation.Language.Parser]::ParseInput($src, [ref]$null, [ref]$null)
  foreach ($fn in $ast.FindAll({ param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -in 'Fill-Ell', 'Draw-Prospector' }, $true)) { . ([scriptblock]::Create($fn.Extent.Text)) }
  $pngs = foreach ($S in 16, 32, 48, 256) {
    $bmp = New-Object Drawing.Bitmap($S, $S); $g = [Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'; $g.Clear([Drawing.Color]::Transparent)
    $r = [float]($S * 0.2); $p = New-Object Drawing.Drawing2D.GraphicsPath; $d = 2 * $r; $w = [float]($S - 1)
    $p.AddArc(0, 0, $d, $d, 180, 90); $p.AddArc($w - $d, 0, $d, $d, 270, 90); $p.AddArc($w - $d, $w - $d, $d, $d, 0, 90); $p.AddArc(0, $w - $d, $d, $d, 90, 90); $p.CloseFigure()
    $lg = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.RectangleF(0, 0, $S, $S)), [Drawing.Color]::FromArgb(64, 70, 86), [Drawing.Color]::FromArgb(30, 32, 40), 90); $g.FillPath($lg, $p)
    $pen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(255, 170, 70), [float][math]::Max(1, $S / 32)); $g.DrawPath($pen, $p)
    Fill-Ell $g ([Drawing.Color]::FromArgb(255, 170, 70)) ($S * 0.34) ($S * 0.8) ($S * 0.32) ($S * 0.14)   # the ball he stands on
    Draw-Prospector $g ([float]($S * 0.5)) ([float]($S * 0.84)) ([float]($S / 56)) 1 0.0 0.3
    $g.Dispose(); $ms = New-Object IO.MemoryStream; $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose(); , @($S, $ms.ToArray()) }
  # .ico container with PNG images (Windows Vista and later)
  $fs = [IO.File]::Create($ico); $bw = New-Object IO.BinaryWriter($fs); $bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$pngs.Count); $off = 6 + 16 * $pngs.Count
  foreach ($im in $pngs) { $sz = $im[0]; $bw.Write([byte]($sz % 256)); $bw.Write([byte]($sz % 256)); $bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$im[1].Length); $bw.Write([uint32]$off); $off += $im[1].Length }
  foreach ($im in $pngs) { $bw.Write($im[1]) }; $bw.Dispose()
  [IO.File]::WriteAllBytes((Join-Path $repo 'docs\images\icon-256.png'), $pngs[-1][1])
}

# ---- compile the launcher with the script embedded
$info = Join-Path $out 'AssemblyInfo.cs'
Set-Content $info @"
using System.Reflection;
[assembly: AssemblyTitle("Backup Prospector")]
[assembly: AssemblyProduct("Backup Prospector")]
[assembly: AssemblyDescription("A live dashboard for drives, backups and file jobs")]
[assembly: AssemblyVersion("$asmVer")]
[assembly: AssemblyFileVersion("$asmVer")]
[assembly: AssemblyInformationalVersion("$version")]
"@ -Encoding UTF8
$exe = Join-Path $dist 'BackupProspector.exe'
$cscArgs = @('/nologo', '/target:winexe', '/platform:x64', '/optimize+', "/out:$exe", "/win32icon:$ico", "/win32manifest:$(Join-Path $repo 'src\Host\app.manifest')", "/reference:$sma", '/reference:System.Windows.Forms.dll', "/resource:$ps1,BackupProspector.ps1", (Join-Path $repo 'src\Host\Program.cs'), $info)
& $csc @cscArgs; if ($LASTEXITCODE) { throw "The C# compiler failed ($LASTEXITCODE)" }
Write-Host ("Built {0} ({1:N0} KB)" -f $exe, ((Get-Item $exe).Length / 1KB))
if (-not $Release) { return }

# ---- daily release: zip, checksums, notes, tag
$name = "BackupProspector-$version"; $stage = Join-Path $out $name; Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue; New-Item -ItemType Directory $stage | Out-Null
Copy-Item $exe, (Join-Path $repo 'README.md'), (Join-Path $repo 'CHANGELOG.md') $stage -ErrorAction SilentlyContinue
Copy-Item (Join-Path $repo 'docs\USER_GUIDE.md') $stage -ErrorAction SilentlyContinue; if (Test-Path (Join-Path $repo 'LICENSE')) { Copy-Item (Join-Path $repo 'LICENSE') $stage }
$zip = Join-Path $dist "$name.zip"; Remove-Item $zip -ErrorAction SilentlyContinue; Compress-Archive -Path "$stage\*" -DestinationPath $zip
$sums = foreach ($f in $exe, $zip) { '{0}  {1}' -f (Get-FileHash $f -Algorithm SHA256).Hash.ToLower(), (Split-Path $f -Leaf) }
Set-Content (Join-Path $dist "$name.sha256.txt") $sums -Encoding ASCII
$last = Git tag -l 'v*' --sort=-creatordate | Select-Object -First 1
$log = if ($last) { Git log --no-merges --format='- %s' "$last..HEAD" } else { Git log --no-merges --format='- %s' }
$notes = @("# Backup Prospector $version", '', "Built $(Get-Date -Format 'yyyy-MM-dd HH:mm') from commit $(Git rev-parse --short HEAD).", '', '## Changes', '') + @($log) + @('', '## SHA-256', '', '```') + @($sums) + @('```')
Set-Content (Join-Path $dist "$name-notes.md") $notes -Encoding UTF8
Git tag -a "v$version" -m "Backup Prospector $version"
Write-Host "Release $version ready in $dist (tag v$version)"
if ($Push) { Git push origin HEAD; Git push origin "v$version"; Write-Host 'Pushed. To publish the zip, attach it to a new GitHub release for this tag.' }


