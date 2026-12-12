# Backup Prospector - a live, animated dashboard for your drives, backups and file jobs, plus tools to find duplicates,
# space hogs and empty folders, compare a backup with its source, and check drive health.
# https://github.com/ (see README.md)   License: MIT
#
# Every display is a widget: drag it by its title bar, resize it from the bottom-right corner; both snap to the grid,
# and neighbours move out of the way. Runs as BackupProspector.exe (built by build\build.ps1) or straight from this
# script (run-dev.cmd). Per-user data lives in %LOCALAPPDATA%\BackupProspector (or $env:BP_HOME).
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
[Windows.Forms.Application]::EnableVisualStyles()
$script:AppName = 'Backup Prospector'
$script:Version = '0.0.0-dev'   # build\build.ps1 stamps the release version here
$script:AppHome = if ($env:BP_HOME) { $env:BP_HOME } else { Join-Path $env:LOCALAPPDATA 'BackupProspector' }
foreach ($d in $script:AppHome, (Join-Path $script:AppHome 'jobs'), (Join-Path $script:AppHome 'reports')) { if (-not (Test-Path $d)) { New-Item -ItemType Directory -Force $d | Out-Null } }
$script:Root = $script:AppHome
$script:LayoutFile = Join-Path $script:AppHome 'layout.json'
$script:OpsLog = Join-Path $script:AppHome 'operations.tsv'   # every change the app's tools make: action, from, to
# settings.json: jobFolders = folders watched for <job>-progress.txt files; logFiles = tab-separated logs shown live;
# alerts = how old a backup may get before a warning
$script:SettingsFile = Join-Path $script:AppHome 'settings.json'
$script:Settings = [ordered]@{ jobFolders = @((Join-Path $script:AppHome 'jobs')); logFiles = @($script:OpsLog); alertFileHistoryHours = 48; alertBackblazeHours = 48 }
if (Test-Path $script:SettingsFile) { try { $j = Get-Content $script:SettingsFile -Raw | ConvertFrom-Json; foreach ($p in $j.PSObject.Properties) { $script:Settings[$p.Name] = $p.Value } } catch {} }
else { try { $script:Settings | ConvertTo-Json | Set-Content $script:SettingsFile -Encoding UTF8 } catch {} }
$script:Logs = @($script:Settings.logFiles | Where-Object { $_ })
# ---------- drives on this PC: every fixed volume with a letter, plus its physical disk ----------
$script:DriveInfo = [ordered]@{}
try {
  $parts = @{}; foreach ($pt in Get-Partition -ErrorAction SilentlyContinue | Where-Object DriveLetter) { $parts[[string]$pt.DriveLetter] = $pt.DiskNumber }
  $disks = @{}; foreach ($pd in Get-PhysicalDisk -ErrorAction SilentlyContinue) { $disks[[int]$pd.DeviceId] = $pd }
  foreach ($v in Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' } | Sort-Object DriveLetter) {
    $l = [string]$v.DriveLetter; $pd = if ($parts.ContainsKey($l)) { $disks[[int]$parts[$l]] }
    $media = if ($pd) { [string]$pd.MediaType } else { 'Unspecified' }; $bus = if ($pd) { [string]$pd.BusType } else { '' }
    $script:DriveInfo[$l] = [ordered]@{ letter = $l; label = $v.FileSystemLabel; fs = $v.FileSystem; size = [double]$v.Size; free = [double]$v.SizeRemaining
      model = $(if ($pd) { $pd.FriendlyName } else { '' }); media = $media; bus = $bus; health = $(if ($pd) { [string]$pd.HealthStatus } else { [string]$v.HealthStatus })
      disk = $(if ($pd) { [int]$pd.DeviceId } else { -1 }); isHdd = ($media -eq 'HDD'); kind = $(if ($media -eq 'HDD') { 'HDD' } elseif ($bus -eq 'NVMe') { 'NVMe SSD' } elseif ($media -eq 'SSD') { "$bus SSD".Trim() } else { "$bus disk".Trim() }) } }
} catch {}
if (-not $script:DriveInfo.Count) { foreach ($d in [IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq 'Fixed' -and $_.IsReady }) { $l = $d.Name.Substring(0, 1)
    $script:DriveInfo[$l] = [ordered]@{ letter = $l; label = $d.VolumeLabel; fs = $d.DriveFormat; size = [double]$d.TotalSize; free = [double]$d.TotalFreeSpace; model = ''; media = ''; bus = ''; health = ''; disk = -1; isHdd = $false; kind = 'disk' } } }
$script:Letters = @($script:DriveInfo.Keys)
# reliability counters (temperature, wear, power-on hours) need admin on most PCs; read them in the background later
$script:Reliability = @{}

function Write-Op([string]$action, [string]$from, [string]$to) { try { Add-Content -LiteralPath $script:OpsLog -Value ("{0}`t{1}`t{2}" -f $action, $from, $to) -Encoding UTF8 } catch {} }
$script:Pos = @{}; $script:Partial = @{}; $script:Seen = @{}; $script:Counts = @{}
$script:Grid = 20; $script:Drag = $null; $script:Widgets = [ordered]@{}; $script:Tip = New-Object Windows.Forms.ToolTip
$script:DStat = @{}; $script:DFree = @{}; $script:Flows = @{}; $script:DelPulse = @{}; $script:Bz = $null; $script:NetUp = 0
function Add-Flow($from, $to, $label, $color) { $k = "$from>$to"; $f = $script:Flows[$k]
  if ($f) { $f.t = Get-Date; $f.n++; $f.label = "$label  $($f.n) files" } else { $script:Flows[$k] = @{ from = $from; to = $to; label = "$label  1 file"; color = $color; t = Get-Date; n = 1; speed = 0.5 } } }
$font = New-Object Drawing.Font('Segoe UI', 9.5)
$bold = New-Object Drawing.Font('Segoe UI Semibold', 12)
$hdrFont = New-Object Drawing.Font('Segoe UI Semibold', 9.5)
$mono = New-Object Drawing.Font('Consolas', 9)
$bg = [Drawing.Color]::FromArgb(24, 25, 28); $panel = [Drawing.Color]::FromArgb(43, 44, 48); $hdrBg = [Drawing.Color]::FromArgb(58, 60, 66)
$fg = [Drawing.Color]::FromArgb(230, 230, 230); $dim = [Drawing.Color]::FromArgb(150, 150, 155); $accent = [Drawing.Color]::FromArgb(90, 170, 255)

function Style($c) { $c.BackColor = $panel; $c.ForeColor = $fg; $c.Font = $font; $c }
function New-Label($text, $f) { $l = New-Object Windows.Forms.Label; $l.UseMnemonic = $false; $l.Text = $text; $l.AutoSize = $true; $l.ForeColor = $fg; if ($f) { $l.Font = $f } else { $l.Font = $font }; $l }
function New-Button($t) { $b = New-Object Windows.Forms.Button; $b.Text = $t; $b.AutoSize = $true; $b.FlatStyle = 'Flat'; $b.BackColor = $panel; $b.ForeColor = $fg; $b.Padding = '6,2,6,2'; $b }
function Fmt-Bytes([double]$b) { if ($b -ge 1TB) { '{0:N2} TB' -f ($b / 1TB) } elseif ($b -ge 1GB) { '{0:N1} GB' -f ($b / 1GB) } elseif ($b -ge 1MB) { '{0:N1} MB' -f ($b / 1MB) } else { '{0:N0} KB' -f ($b / 1KB) } }
function Set-DoubleBuffered($c) { [Windows.Forms.Control].GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance').SetValue($c, $true, $null) }

$form = New-Object Windows.Forms.Form
$form.Text = $script:AppName; if ($env:BP_EXE -and (Test-Path $env:BP_EXE)) { try { $form.Icon = [Drawing.Icon]::ExtractAssociatedIcon($env:BP_EXE) } catch {} }; $form.Size = New-Object Drawing.Size(1580, 960); $form.MinimumSize = New-Object Drawing.Size(640, 420)
$wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea; if ($wa.Width -lt 1600 -or $wa.Height -lt 980) { $form.WindowState = 'Maximized' }   # small screens: use all of it
$form.StartPosition = 'CenterScreen'; $form.BackColor = $bg; $form.ForeColor = $fg; $form.Font = $font; $form.FormBorderStyle = 'Sizable'

# ---------- canvas with grid ----------
$canvas = New-Object Windows.Forms.Panel; $canvas.Dock = 'Fill'; $canvas.BackColor = $bg; $canvas.AutoScroll = $true; Set-DoubleBuffered $canvas
$script:ShowGrid = $true
$canvas.Add_Paint({ param($s, $e)
  if (-not $script:ShowGrid) { return }
  $g = $script:Grid; $b = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(55, 57, 62)); $off = $canvas.AutoScrollPosition
  for ($x = $off.X % $g; $x -lt $canvas.ClientSize.Width; $x += $g) { for ($y = $off.Y % $g; $y -lt $canvas.ClientSize.Height; $y += $g) { $e.Graphics.FillRectangle($b, $x, $y, 2, 2) } }
  $b.Dispose() })
$canvas.Add_Scroll({ $canvas.Invalidate() })

# ---------- toolbar ----------
$bar0 = New-Object Windows.Forms.FlowLayoutPanel; $bar0.Dock = 'Top'; $bar0.AutoSize = $true; $bar0.BackColor = $panel; $bar0.Padding = '6,4,6,4'
$gridBox = New-Object Windows.Forms.ComboBox; $gridBox.DropDownStyle = 'DropDownList'; $gridBox.Width = 70; [void]$gridBox.Items.AddRange(@('10', '20', '40')); $gridBox.SelectedItem = '20'
$gridBox.Add_SelectedIndexChanged({ $script:Grid = [int]$gridBox.SelectedItem; $canvas.Invalidate() })
$showGrid = New-Object Windows.Forms.CheckBox; $showGrid.Text = 'Show grid'; $showGrid.Checked = $true; $showGrid.AutoSize = $true; $showGrid.ForeColor = $fg
$showGrid.Add_CheckedChanged({ $script:ShowGrid = $showGrid.Checked; $canvas.Invalidate() })
$lock = New-Object Windows.Forms.CheckBox; $lock.Text = 'Lock layout'; $lock.AutoSize = $true; $lock.ForeColor = $fg
$reset = New-Button 'Reset layout'
$status = New-Label 'Ready' $null; $status.ForeColor = $dim; $status.Margin = '20,6,0,0'
$gl = New-Label 'Grid' $null; $gl.Margin = '0,6,0,0'
$bar0.Controls.AddRange(@($gl, $gridBox, $showGrid, $lock, $reset, $status))
$form.Controls.Add($canvas); $form.Controls.Add($bar0)

# ---------- widget frame: drag by title, resize by corner, snap to grid ----------
function Snap([double]$v) { [int]([math]::Round($v / $script:Grid) * $script:Grid) }
$onDown = { param($s, $e)
  if ($e.Button -ne 'Left' -or $lock.Checked) { return }
  $w = $s.Tag; $w.BringToFront()
  $script:Drag = @{ w = $w; mode = $s.Name; p0 = [Windows.Forms.Cursor]::Position; l0 = $w.Location; s0 = $w.Size; orig = (Get-Bounds) }; $w.Invalidate() }
$onMove = { param($s, $e)
  $d = $script:Drag; if (-not $d) { return }
  $p = [Windows.Forms.Cursor]::Position; $dx = $p.X - $d.p0.X; $dy = $p.Y - $d.p0.Y; $o = $canvas.AutoScrollPosition
  if ($d.mode -eq 'grip') { $sz = New-Object Drawing.Size([math]::Max(200, (Snap ($d.s0.Width + $dx))), [math]::Max(100, (Snap ($d.s0.Height + $dy)))); if ($sz -eq $d.w.Size) { return }; $d.w.Size = $sz }
  else { $x = [math]::Max(0, (Snap ($d.l0.X - $o.X + $dx))) + $o.X; $y = [math]::Max(0, (Snap ($d.l0.Y - $o.Y + $dy))) + $o.Y; $pt = New-Object Drawing.Point($x, $y); if ($pt -eq $d.w.Location) { return }; $d.w.Location = $pt }
  Resolve-Overlaps $d.w $d.orig }

# ---------- keep widgets apart: whatever the moved or resized widget now covers is pushed out of the way ----------
# Neighbours are worked out from where everything was when the drag began, so they spring back when you shrink or move away.
$script:Gap = 20
function Get-Bounds { $m = @{}; foreach ($k in $script:Widgets.Keys) { $w = $script:Widgets[$k]; if ($w.Visible) { $m[$k] = $w.Bounds } }; $m }
function Resolve-Overlaps($mover, $orig) {
  $gap = $script:Gap; $o = $canvas.AutoScrollPosition; $mk = $mover.Tag
  $R = @{}; foreach ($k in $orig.Keys) { if ($k -ne $mk -and $script:Widgets[$k].Visible) { $R[$k] = $orig[$k] } }; $R[$mk] = $mover.Bounds
  $queue = New-Object Collections.Generic.Queue[string]; $queue.Enqueue($mk); $guard = 0
  while ($queue.Count -and $guard++ -lt 400) { $ak = $queue.Dequeue(); $a = $R[$ak]
    foreach ($bk in @($R.Keys)) { if ($bk -eq $ak -or $bk -eq $mk) { continue }; $b = $R[$bk]
      $zone = New-Object Drawing.Rectangle(($a.X - $gap + 1), ($a.Y - $gap + 1), ($a.Width + 2 * $gap - 2), ($a.Height + 2 * $gap - 2)); if (-not $zone.IntersectsWith($b)) { continue }
      # which side b started on, relative to a (from the drag's start), decides the push direction
      $ao = if ($orig[$ak]) { $orig[$ak] } else { $a }; $bo = if ($orig[$bk]) { $orig[$bk] } else { $b }
      $dir = if ($bo.X -ge $ao.Right) { 'R' } elseif ($bo.Y -ge $ao.Bottom) { 'D' } elseif ($bo.Right -le $ao.X) { 'L' } elseif ($bo.Bottom -le $ao.Y) { 'U' }
             else { $nx = (($bo.X + $bo.Width / 2) - ($ao.X + $ao.Width / 2)) / (($ao.Width + $bo.Width) / 2); $ny = (($bo.Y + $bo.Height / 2) - ($ao.Y + $ao.Height / 2)) / (($ao.Height + $bo.Height) / 2)
                    if ([math]::Abs($nx) -ge [math]::Abs($ny)) { if ($nx -ge 0) { 'R' } else { 'L' } } else { if ($ny -ge 0) { 'D' } else { 'U' } } }
      if ($dir -eq 'L' -and ($a.X - $gap - $b.Width - $o.X) -lt 0) { $dir = 'D' }; if ($dir -eq 'U' -and ($a.Y - $gap - $b.Height - $o.Y) -lt 0) { $dir = 'R' }
      switch ($dir) { 'R' { $b.X = $a.Right + $gap } 'D' { $b.Y = $a.Bottom + $gap } 'L' { $b.X = $a.X - $gap - $b.Width } 'U' { $b.Y = $a.Y - $gap - $b.Height } }
      $R[$bk] = $b; $queue.Enqueue($bk) } }
  $canvas.SuspendLayout(); foreach ($k in $R.Keys) { if ($k -ne $mk -and $script:Widgets[$k].Bounds -ne $R[$k]) { $script:Widgets[$k].Bounds = $R[$k] } }; $canvas.ResumeLayout() }
$onUp = { if ($script:Drag) { $dw = $script:Drag.w; $script:Drag = $null; $dw.Invalidate(); Save-Layout } }

# Card frame like the flow map's drive cards: rounded corners, a coloured border per widget, a gradient title strip
$script:WidgetColor = @{ files = @(60, 180, 160); flow = @(70, 120, 200); job = @(90, 170, 255); backups = @(226, 30, 42)
  activity = @(120, 210, 140); drives = @(70, 120, 200); log = @(255, 170, 70); jobs = @(200, 160, 255) }
$script:CardPad = 5; $script:CardRadius = 10
function Card-Path([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
  $p = New-Object Drawing.Drawing2D.GraphicsPath; $d = 2 * $r
  $p.AddArc($x, $y, $d, $d, 180, 90); $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90); $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90); $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90); $p.CloseFigure(); $p }
$onCardPaint = { param($s, $e)
  $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'; $rgb = $script:WidgetColor[$s.Tag]; if (-not $rgb) { $rgb = @(90, 170, 255) }
  $base = [Drawing.Color]::FromArgb($rgb[0], $rgb[1], $rgb[2]); $hot = $script:Drag -and $script:Drag.w -eq $s
  $W = $s.ClientSize.Width; $H = $s.ClientSize.Height; $r = $script:CardRadius
  if ($hot) { for ($i = 3; $i -ge 1; $i--) { $gp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(35, $base), [float](2 * $i)); $pp = Card-Path $i $i ($W - 2 * $i - 1) ($H - 2 * $i - 1) $r; $g.DrawPath($gp, $pp); $gp.Dispose(); $pp.Dispose() } }
  $card = Card-Path 1.5 1.5 ($W - 3.5) ($H - 3.5) $r
  $fb = New-Object Drawing.SolidBrush($panel); $g.FillPath($fb, $card); $fb.Dispose()
  # title strip: lighter gradient, clipped to the card's rounded top
  $hh = $script:CardPad + 26; $g.SetClip($card)
  $lg = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.RectangleF(0, 0, $W, $hh)), [Drawing.Color]::FromArgb(68, 72, 82), [Drawing.Color]::FromArgb(50, 52, 58), 90); $g.FillRectangle($lg, 0, 0, $W, $hh); $lg.Dispose()
  $ab = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(200, $base)); $g.FillRectangle($ab, 0, 0, $W, 3); $ab.Dispose(); $g.ResetClip()
  $sp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(60, 0, 0, 0)); $g.DrawLine($sp, $script:CardPad, $hh, $W - $script:CardPad, $hh); $sp.Dispose()
  $bp = New-Object Drawing.Pen([Drawing.Color]::FromArgb($(if ($hot) { 255 } else { 150 }), $base), [float]$(if ($hot) { 2 } else { 1.5 })); $g.DrawPath($bp, $card); $bp.Dispose(); $card.Dispose() }
$onCardResize = { param($s, $e)
  $p = Card-Path 0 0 $s.Width $s.Height ($script:CardRadius + 1); $old = $s.Region; $s.Region = New-Object Drawing.Region($p); $p.Dispose(); if ($old) { $old.Dispose() }; $s.Invalidate() }

function New-Widget($key, $title, $content) {
  $w = New-Object Windows.Forms.Panel; $w.BackColor = $bg; $w.Padding = New-Object Windows.Forms.Padding($script:CardPad); $w.Tag = $key; Set-DoubleBuffered $w
  $w.Add_Paint($onCardPaint); $w.Add_Resize($onCardResize)
  $hdr = New-Object Windows.Forms.Label; $hdr.Text = "  $title"; $hdr.Dock = 'Top'; $hdr.Height = 26; $hdr.BackColor = [Drawing.Color]::Transparent; $hdr.ForeColor = $fg
  $hdr.Font = $hdrFont; $hdr.TextAlign = 'MiddleLeft'; $hdr.Cursor = [Windows.Forms.Cursors]::SizeAll; $hdr.Name = 'header'; $hdr.Tag = $w
  $body = New-Object Windows.Forms.Panel; $body.Dock = 'Fill'; $body.BackColor = $panel; $body.Padding = '6,6,6,6'
  $content.Dock = 'Fill'; $body.Controls.Add($content)
  $w.Controls.Add($body); $w.Controls.Add($hdr)
  # title-bar buttons: minimize (to the taskbar) and close (reopen from the Widgets menu)
  foreach ($bt in @(@('min', [string][char]0xE921, 'Minimize to the taskbar'), @('close', [string][char]0xE8BB, 'Close (reopen from the Widgets menu)'))) {
    $b = New-Object Windows.Forms.Label; $b.Name = $bt[0]; $b.Tag = $key; $b.Text = $bt[1]; $b.Font = New-Object Drawing.Font('Segoe MDL2 Assets', 7.5); $b.ForeColor = $dim
    $b.Dock = 'Right'; $b.Width = 30; $b.TextAlign = 'MiddleCenter'; $b.BackColor = [Drawing.Color]::Transparent; $b.Cursor = [Windows.Forms.Cursors]::Hand
    $b.Add_MouseEnter({ param($s) $s.ForeColor = [Drawing.Color]::White; $s.BackColor = $(if ($s.Name -eq 'close') { [Drawing.Color]::FromArgb(196, 43, 28) } else { [Drawing.Color]::FromArgb(84, 88, 98) }) })
    $b.Add_MouseLeave({ param($s) $s.ForeColor = $dim; $s.BackColor = [Drawing.Color]::Transparent })
    $b.Add_Click({ param($s) if ($s.Name -eq 'close') { Close-Widget $s.Tag } else { Minimize-Widget $s.Tag } })
    $script:Tip.SetToolTip($b, $bt[2]); $hdr.Controls.Add($b) }
  $grip = New-Object Windows.Forms.Label; $grip.Name = 'grip'; $grip.Tag = $w; $grip.Size = New-Object Drawing.Size(16, 16); $grip.Text = [string][char]0x25E2
  $grip.ForeColor = $dim; $grip.BackColor = $panel; $grip.Font = New-Object Drawing.Font('Segoe UI', 9); $grip.Cursor = [Windows.Forms.Cursors]::SizeNWSE
  $w.Controls.Add($grip); $grip.BringToFront()
  $w.Add_Resize({ param($s, $e) $g = $s.Controls['grip']; $g.Location = New-Object Drawing.Point(($s.ClientSize.Width - 22), ($s.ClientSize.Height - 22)) })
  foreach ($c in $hdr, $grip) { $c.Add_MouseDown($onDown); $c.Add_MouseMove($onMove); $c.Add_MouseUp($onUp) }
  $canvas.Controls.Add($w); $script:Widgets[$key] = $w; $w }

$script:Default = [ordered]@{
  files = @(0, 0, 380, 860); flow = @(400, 0, 720, 400); job = @(1140, 0, 400, 160); backups = @(1140, 180, 400, 240)
  activity = @(400, 420, 720, 220); drives = @(1140, 440, 400, 200); log = @(400, 660, 720, 200); jobs = @(1140, 660, 400, 200) }
function Apply-Layout($map) { $o = $canvas.AutoScrollPosition
  # widgets missing from a saved layout (added in a newer version) go below everything else
  $bottom = 0; foreach ($k in $map.Keys) { $bottom = [math]::Max($bottom, $map[$k][1] + $map[$k][3]) }; $nextX = 0
  foreach ($k in $script:Widgets.Keys) { $r = $map[$k]
    if (-not $r) { $d = $script:Default[$k]; if ($map.Count) { $r = @($nextX, (Snap ($bottom + 20)), $d[2], $d[3]); $nextX += $d[2] + 20 } else { $r = $d } }
    $script:Widgets[$k].SetBounds($r[0] + $o.X, $r[1] + $o.Y, $r[2], $r[3]) } }
function Get-LayoutMap { $o = $canvas.AutoScrollPosition; $map = [ordered]@{}
  # 5th value: 1 = shown, 2 = minimized (on the taskbar), 0 = closed
  foreach ($k in $script:Widgets.Keys) { $w = $script:Widgets[$k]; $st = if ($w.Visible) { 1 } elseif ($script:Minimized.Contains($k)) { 2 } else { 0 }
    $map[$k] = @(($w.Left - $o.X), ($w.Top - $o.Y), $w.Width, $w.Height, $st) }
  $map }
function Save-Layout([string]$path = $script:LayoutFile) { try { Get-LayoutMap | ConvertTo-Json -Compress | Set-Content $path -Encoding UTF8 } catch {} }
function Load-Layout([string]$path = $script:LayoutFile) { $map = @{}
  if (Test-Path $path) { try { $j = Get-Content $path -Raw | ConvertFrom-Json; foreach ($p in $j.PSObject.Properties) { $map[$p.Name] = @($p.Value) } } catch {} }
  Apply-Layout $map; $script:Minimized.Clear()
  foreach ($k in $script:Widgets.Keys) { $r = $map[$k]; $st = if ($r -and $r.Count -ge 5) { [int]$r[4] } else { 1 }
    $script:Widgets[$k].Visible = ($st -eq 1); if ($st -eq 2) { $script:Minimized.Add($k) } }
  Update-Taskbar }
$reset.Add_Click({ Apply-Layout @{}; $script:Minimized.Clear(); foreach ($w in $script:Widgets.Values) { $w.Visible = $true }; Update-Taskbar; Save-Layout })

# ---------- minimize / close / restore ----------
$script:Minimized = New-Object Collections.Generic.List[string]
function Widget-Title($k) { $script:Widgets[$k].Controls['header'].Text.Trim() }
function Minimize-Widget($k) { $script:Widgets[$k].Visible = $false; if (-not $script:Minimized.Contains($k)) { $script:Minimized.Add($k) }; Update-Taskbar; Save-Layout
  $status.Text = "Minimized $(Widget-Title $k) - click it on the taskbar to bring it back" }
function Close-Widget($k) { $script:Widgets[$k].Visible = $false; [void]$script:Minimized.Remove($k); Update-Taskbar; Save-Layout
  $status.Text = "Closed $(Widget-Title $k) - reopen it from the Widgets menu" }
function Restore-Widget($k) { $w = $script:Widgets[$k]; [void]$script:Minimized.Remove($k)
  $orig = Get-Bounds; $w.Visible = $true; $w.BringToFront(); Resolve-Overlaps $w $orig   # make room where it was
  $canvas.ScrollControlIntoView($w); Update-Taskbar; Save-Layout; $status.Text = "Restored $(Widget-Title $k)" }

# ---------- taskbar: minimized widgets, styled like the cards ----------
$taskbar = New-Object Windows.Forms.Panel; $taskbar.Dock = 'Bottom'; $taskbar.Height = 44; $taskbar.BackColor = $bg; Set-DoubleBuffered $taskbar
$taskbar.Add_Paint({ param($s, $e) $g = $e.Graphics; $W = $s.ClientSize.Width; $H = $s.ClientSize.Height
  $lg = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.RectangleF(0, 0, $W, $H)), [Drawing.Color]::FromArgb(58, 61, 70), [Drawing.Color]::FromArgb(36, 37, 42), 90); $g.FillRectangle($lg, 0, 0, $W, $H); $lg.Dispose()
  $tp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(150, $accent), 1.5); $g.DrawLine($tp, 0, 0.75, $W, 0.75); $tp.Dispose() })
$tbItems = New-Object Windows.Forms.FlowLayoutPanel; $tbItems.Dock = 'Fill'; $tbItems.BackColor = [Drawing.Color]::Transparent; $tbItems.Padding = '8,6,0,0'; $tbItems.WrapContents = $false
$tbClock = New-Object Windows.Forms.Label; $tbClock.Dock = 'Right'; $tbClock.Width = 190; $tbClock.TextAlign = 'MiddleRight'; $tbClock.ForeColor = $dim; $tbClock.BackColor = [Drawing.Color]::Transparent; $tbClock.Padding = '0,0,12,0'
$tbEmpty = New-Object Windows.Forms.Label; $tbEmpty.AutoSize = $true; $tbEmpty.ForeColor = [Drawing.Color]::FromArgb(110, 112, 120); $tbEmpty.BackColor = [Drawing.Color]::Transparent; $tbEmpty.Margin = '4,8,0,0'
$tbEmpty.Text = 'Minimized widgets appear here'
$taskbar.Controls.Add($tbItems); $taskbar.Controls.Add($tbClock); $tbItems.BringToFront()
$form.Controls.Add($taskbar)
function New-TaskButton($k) {
  $b = New-Object Windows.Forms.Label; $b.Tag = $k; $b.Size = New-Object Drawing.Size(178, 32); $b.Margin = '0,0,8,0'; $b.Cursor = [Windows.Forms.Cursors]::Hand; Set-DoubleBuffered $b
  $script:Tip.SetToolTip($b, "Restore $(Widget-Title $k)")
  $b.Add_MouseEnter({ param($s) $script:HotTask = $s.Tag; $s.Invalidate() }); $b.Add_MouseLeave({ param($s) $script:HotTask = $null; $s.Invalidate() })
  $b.Add_Click({ param($s) Restore-Widget $s.Tag })
  $b.Add_Paint({ param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'; $k = $s.Tag; $rgb = $script:WidgetColor[$k]; $base = [Drawing.Color]::FromArgb($rgb[0], $rgb[1], $rgb[2]); $hot = ($script:HotTask -eq $k)
    $p = Card-Path 1 1 ($s.Width - 3) ($s.Height - 3) 8
    $lg = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.RectangleF(0, 0, $s.Width, $s.Height)), $(if ($hot) { [Drawing.Color]::FromArgb(80, 85, 98) } else { [Drawing.Color]::FromArgb(64, 68, 78) }), [Drawing.Color]::FromArgb(40, 42, 48), 90)
    $g.FillPath($lg, $p); $lg.Dispose()
    if ($hot) { $gl = New-Object Drawing.Pen([Drawing.Color]::FromArgb(60, $base), 4); $g.DrawPath($gl, $p); $gl.Dispose() }
    $bp = New-Object Drawing.Pen([Drawing.Color]::FromArgb($(if ($hot) { 255 } else { 160 }), $base), 1.5); $g.DrawPath($bp, $p); $bp.Dispose(); $p.Dispose()
    $db = New-Object Drawing.SolidBrush($base); $g.FillEllipse($db, 11, ($s.Height / 2 - 5), 10, 10); $db.Dispose()
    $tb = New-Object Drawing.SolidBrush($fg); $sf = New-Object Drawing.StringFormat; $sf.LineAlignment = 'Center'; $sf.Trimming = 'EllipsisCharacter'; $sf.FormatFlags = 'NoWrap'
    $g.DrawString((Widget-Title $k), $hdrFont, $tb, (New-Object Drawing.RectangleF(28, 0, ($s.Width - 52), $s.Height)), $sf); $tb.Dispose(); $sf.Dispose()
    $ib = New-Object Drawing.SolidBrush($(if ($hot) { [Drawing.Color]::White } else { $dim })); $g.DrawString([string][char]0xE923, (New-Object Drawing.Font('Segoe MDL2 Assets', 7.5)), $ib, ($s.Width - 22), ($s.Height / 2 - 6)); $ib.Dispose() })
  $b }
function Update-Taskbar {
  $tbItems.SuspendLayout(); $tbItems.Controls.Clear()
  if ($script:Minimized.Count) { foreach ($k in $script:Minimized) { $tbItems.Controls.Add((New-TaskButton $k)) } } else { $tbItems.Controls.Add($tbEmpty) }
  $tbItems.ResumeLayout(); Update-Clock }
function Update-Clock { $closed = @($script:Widgets.Keys | Where-Object { -not $script:Widgets[$_].Visible -and -not $script:Minimized.Contains($_) }).Count
  $tbClock.Text = $(if ($closed) { "$closed closed  |  " } else { '' }) + (Get-Date).ToString('ddd h:mm tt') }

# ---------- online backup services: pick one for the flow map, link an account, monitor the local client ----------
# Monitoring reads only what each service's own app leaves on this PC (is it installed and running, its synced folder,
# changes in that folder). "Link account" opens the service's own sign-in page in your browser: Backup Prospector never
# sees, asks for or stores a password or token.
function Get-JsonPath($file, [string[]]$props) { try { $j = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json; foreach ($p in $props) { $j = $j.$p }; [string]$j } catch { $null } }
function Find-LabelledDrive($pattern) { try { (Get-Volume | Where-Object { $_.DriveLetter -and $_.FileSystemLabel -match $pattern } | Select-Object -First 1).DriveLetter } catch { $null } }
$script:CloudCatalog = [ordered]@{
  backblaze = @{ name = 'Backblaze'; kind = 'backup'; color = @(226, 30, 42); proc = 'bztransmit|bzserv|bzbui'; detect = { Test-Path 'C:\ProgramData\Backblaze\bzdata' }; folder = { $null }
    signin = 'https://secure.backblaze.com/user_signin.htm'; get = 'https://www.backblaze.com/cloud-backup/personal' }
  onedrive  = @{ name = 'OneDrive'; kind = 'sync'; color = @(40, 120, 220); proc = '^OneDrive$'; detect = { Test-Path "$env:LOCALAPPDATA\Microsoft\OneDrive\OneDrive.exe" }
    folder = { $p = (Get-ItemProperty 'HKCU:\Software\Microsoft\OneDrive\Accounts\Personal' -ErrorAction SilentlyContinue).UserFolder; if (-not $p) { $p = $env:OneDrive }; $p }
    signin = 'https://onedrive.live.com/login/'; get = 'https://www.microsoft.com/microsoft-365/onedrive/download' }
  gdrive    = @{ name = 'Google Drive'; kind = 'sync'; color = @(30, 160, 90); proc = 'GoogleDriveFS'; detect = { Test-Path "$env:ProgramFiles\Google\Drive File Stream" }
    folder = { $l = Find-LabelledDrive '^Google Drive'; if ($l) { "${l}:\My Drive" } elseif (Test-Path "$env:USERPROFILE\Google Drive") { "$env:USERPROFILE\Google Drive" } }
    signin = 'https://drive.google.com/'; get = 'https://www.google.com/drive/download/' }
  dropbox   = @{ name = 'Dropbox'; kind = 'sync'; color = @(0, 97, 254); proc = '^Dropbox$'; detect = { (Test-Path "$env:LOCALAPPDATA\Dropbox\info.json") -or (Test-Path "$env:APPDATA\Dropbox\info.json") }
    folder = { foreach ($f in "$env:LOCALAPPDATA\Dropbox\info.json", "$env:APPDATA\Dropbox\info.json") { if (Test-Path $f) { $p = Get-JsonPath $f 'personal', 'path'; if (-not $p) { $p = Get-JsonPath $f 'business', 'path' }; if ($p) { return $p } } } }
    signin = 'https://www.dropbox.com/login'; get = 'https://www.dropbox.com/install' }
  icloud    = @{ name = 'iCloud Drive'; kind = 'sync'; color = @(90, 160, 240); proc = 'iCloudDrive|iCloudServices'; detect = { Test-Path "$env:USERPROFILE\iCloudDrive" }; folder = { if (Test-Path "$env:USERPROFILE\iCloudDrive") { "$env:USERPROFILE\iCloudDrive" } }
    signin = 'https://www.icloud.com/'; get = 'https://apps.microsoft.com/detail/9pktq5699m62' }
  idrive    = @{ name = 'IDrive'; kind = 'backup'; color = @(20, 110, 190); proc = '^IDrive'; detect = { (Test-Path "${env:ProgramFiles(x86)}\IDriveWindows") -or (Test-Path "$env:ProgramFiles\IDriveWindows") }; folder = { $null }
    signin = 'https://www.idrive.com/idrive/login/loginForm'; get = 'https://www.idrive.com/online-backup-download' }
  carbonite = @{ name = 'Carbonite'; kind = 'backup'; color = @(0, 150, 140); proc = 'Carbonite'; detect = { (Test-Path "$env:ProgramFiles\Carbonite") -or (Test-Path "${env:ProgramFiles(x86)}\Carbonite") }; folder = { $null }
    signin = 'https://account.carbonite.com/'; get = 'https://www.carbonite.com/' }
  crashplan = @{ name = 'CrashPlan'; kind = 'backup'; color = @(120, 190, 60); proc = 'CrashPlan|Code42'; detect = { (Test-Path "$env:ProgramFiles\CrashPlan") -or (Test-Path "$env:ProgramFiles\Code42") }; folder = { $null }
    signin = 'https://www.crashplan.com/en-us/login/'; get = 'https://www.crashplan.com/' }
  acronis   = @{ name = 'Acronis True Image'; kind = 'backup'; color = @(30, 100, 200); proc = 'TrueImage|Acronis'; detect = { Test-Path "${env:ProgramFiles(x86)}\Acronis" }; folder = { $null }
    signin = 'https://account.acronis.com/'; get = 'https://www.acronis.com/products/true-image/' }
  pcloud    = @{ name = 'pCloud'; kind = 'sync'; color = @(23, 189, 206); proc = '^pCloud'; detect = { Test-Path "$env:ProgramFiles\pCloud Drive" }; folder = { $l = Find-LabelledDrive '^pCloud'; if ($l) { "${l}:\" } }
    signin = 'https://my.pcloud.com/'; get = 'https://www.pcloud.com/download-free-online-cloud-file-storage.html' }
  box       = @{ name = 'Box'; kind = 'sync'; color = @(0, 97, 213); proc = '^Box$'; detect = { Test-Path "$env:ProgramFiles\Box\Box" }; folder = { if (Test-Path "$env:USERPROFILE\Box") { "$env:USERPROFILE\Box" } }
    signin = 'https://account.box.com/login'; get = 'https://www.box.com/resources/downloads' }
  mega      = @{ name = 'MEGA'; kind = 'sync'; color = @(217, 39, 46); proc = 'MEGAsync'; detect = { Test-Path "$env:LOCALAPPDATA\MEGAsync" }; folder = { if (Test-Path "$env:USERPROFILE\MEGA") { "$env:USERPROFILE\MEGA" } }
    signin = 'https://mega.nz/login'; get = 'https://mega.io/desktop' }
  syncdotcom = @{ name = 'Sync.com'; kind = 'sync'; color = @(30, 140, 230); proc = '^Sync( |$)|SyncApp'; detect = { Test-Path "${env:ProgramFiles(x86)}\Sync.com" }; folder = { if (Test-Path "$env:USERPROFILE\Sync") { "$env:USERPROFILE\Sync" } }
    signin = 'https://cp.sync.com/login'; get = 'https://www.sync.com/install/' } }
# settings: onlineBackups = { id: { monitor, folder, linkedOn } }, primaryCloud = id or 'none'
$script:Cloud = @{}; if ($script:Settings.onlineBackups) { foreach ($p in $script:Settings.onlineBackups.PSObject.Properties) { $script:Cloud[$p.Name] = @{ monitor = [bool]$p.Value.monitor; folder = [string]$p.Value.folder; linkedOn = [string]$p.Value.linkedOn } } }
function Save-Settings { $o = [ordered]@{}; foreach ($k in $script:Cloud.Keys) { $o[$k] = $script:Cloud[$k] }; $script:Settings.onlineBackups = $o
  try { $script:Settings | ConvertTo-Json -Depth 5 | Set-Content $script:SettingsFile -Encoding UTF8 } catch {} }
function Test-CloudInstalled($id) { try { [bool](& $script:CloudCatalog[$id].detect) } catch { $false } }
$script:ProcNames = @(); $script:ProcAt = [datetime]::MinValue
function Test-CloudRunning($id) { if (((Get-Date) - $script:ProcAt).TotalSeconds -gt 10) { $script:ProcNames = @(Get-Process | ForEach-Object ProcessName); $script:ProcAt = Get-Date }
  $rx = $script:CloudCatalog[$id].proc; [bool]($script:ProcNames | Where-Object { $_ -match $rx } | Select-Object -First 1) }
function Get-CloudFolder($id) { $c = $script:Cloud[$id]; if ($c -and $c.folder) { return $c.folder }; try { & $script:CloudCatalog[$id].folder } catch { $null } }
# first run: monitor every service found on this PC; Backblaze (richest status) or the first one found goes on the flow map
if (-not $script:Settings.Contains('primaryCloud') -or -not $script:Settings.primaryCloud) {
  $found = @($script:CloudCatalog.Keys | Where-Object { Test-CloudInstalled $_ }); foreach ($id in $found) { if (-not $script:Cloud[$id]) { $script:Cloud[$id] = @{ monitor = $true; folder = ''; linkedOn = '' } } }
  $script:Settings.primaryCloud = $(if ($found -contains 'backblaze') { 'backblaze' } elseif ($found.Count) { $found[0] } else { 'none' }); Save-Settings }
$script:Primary = [string]$script:Settings.primaryCloud
# live change counters for synced folders (FileSystemWatcher; events are queued and read by the 1-second timer)
$script:CloudWatch = @{}; $script:CloudStats = @{}
function Start-CloudWatchers {
  foreach ($w in $script:CloudWatch.Values) { try { $w.EnableRaisingEvents = $false; $w.Dispose() } catch {} }; $script:CloudWatch = @{}
  foreach ($id in @($script:Cloud.Keys)) { if (-not $script:Cloud[$id].monitor) { continue }; $f = Get-CloudFolder $id
    if (-not $script:CloudStats[$id]) { $script:CloudStats[$id] = @{ changes = 0; last = $null; lastFile = ''; q = [Collections.Concurrent.ConcurrentQueue[string]]::new() } }
    if ($f -and (Test-Path -LiteralPath $f)) { try { $w = New-Object IO.FileSystemWatcher($f); $w.IncludeSubdirectories = $true; $w.NotifyFilter = 'FileName, LastWrite, Size'; $w.InternalBufferSize = 65536
        $q = $script:CloudStats[$id].q; $h = { $Event.MessageData.Enqueue($EventArgs.FullPath) }.GetNewClosure()
        foreach ($ev in 'Changed', 'Created', 'Renamed', 'Deleted') { [void](Register-ObjectEvent $w $ev -MessageData $q -Action { $Event.MessageData.Enqueue($EventArgs.FullPath) }) }
        $w.EnableRaisingEvents = $true; $script:CloudWatch[$id] = $w } catch {} } } }
function Update-CloudStats { foreach ($id in @($script:CloudStats.Keys)) { $s = $script:CloudStats[$id]; $p = $null; $n = 0
    while ($s.q.TryDequeue([ref]$p)) { $n++; $s.lastFile = $p }; if ($n) { $s.changes += $n; $s.last = Get-Date } } }
function Get-CloudStatus($id) { $cat = $script:CloudCatalog[$id]; $inst = Test-CloudInstalled $id; $run = Test-CloudRunning $id; $f = Get-CloudFolder $id; $s = $script:CloudStats[$id]
  $state = if (-not $inst -and -not $run) { 'not installed' } elseif (-not $run) { 'installed, not running' } elseif ($s -and $s.last -and ((Get-Date) - $s.last).TotalSeconds -lt 15) { 'syncing' } else { 'running' }
  if ($id -eq 'backblaze' -and $script:Bz) { $state = $(if ($script:Bz.state -eq 'transmitting') { 'uploading' } else { [string]$script:Bz.state }) }
  @{ id = $id; name = $cat.name; kind = $cat.kind; installed = $inst; running = $run; folder = $f; state = $state; stats = $s; linkedOn = $(if ($script:Cloud[$id]) { $script:Cloud[$id].linkedOn }) } }
function Set-PrimaryCloud($id) { $script:Primary = $id; $script:Settings.primaryCloud = $id
  if ($id -ne 'none' -and -not $script:Cloud[$id]) { $script:Cloud[$id] = @{ monitor = $true; folder = ''; linkedOn = '' } } elseif ($id -ne 'none') { $script:Cloud[$id].monitor = $true }
  Save-Settings; Start-CloudWatchers; Reset-FlowNodes; $cloudBtn.Invalidate(); $status.Text = $(if ($id -eq 'none') { 'Flow map: no online backup shown' } else { "Flow map shows $($script:CloudCatalog[$id].name)" }) }
function Link-CloudAccount($id) { $cat = $script:CloudCatalog[$id]
  $r = [Windows.Forms.MessageBox]::Show("Backup Prospector will open $($cat.name)'s own sign-in page in your web browser.`r`n`r`nSign in there (and in the $($cat.name) app, if you use it). Backup Prospector never sees or stores your password; it monitors the app on this PC.`r`n`r`nOpen the sign-in page now?", "Link $($cat.name)", 'OKCancel', 'Information')
  if ($r -ne 'OK') { return }; Start-Process $cat.signin
  if (-not $script:Cloud[$id]) { $script:Cloud[$id] = @{ monitor = $true; folder = ''; linkedOn = '' } }; $script:Cloud[$id].monitor = $true; $script:Cloud[$id].linkedOn = (Get-Date).ToString('yyyy-MM-dd')
  Save-Settings; Start-CloudWatchers; Write-Op 'link' $cat.name $cat.signin }
function Pick-CloudFolder($id) { $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = "Choose the folder $($script:CloudCatalog[$id].name) keeps in sync"; $cur = Get-CloudFolder $id; if ($cur) { $d.SelectedPath = $cur }
  if ($d.ShowDialog() -eq 'OK') { if (-not $script:Cloud[$id]) { $script:Cloud[$id] = @{ monitor = $true; folder = ''; linkedOn = '' } }; $script:Cloud[$id].folder = $d.SelectedPath; $script:Cloud[$id].monitor = $true; Save-Settings; Start-CloudWatchers } }
# taskbar button (left) that opens the services menu
$script:CloudHot = $false
$cloudBtn = New-Object Windows.Forms.Label; $cloudBtn.Dock = 'Left'; $cloudBtn.Width = 250; $cloudBtn.Cursor = [Windows.Forms.Cursors]::Hand; $cloudBtn.BackColor = [Drawing.Color]::Transparent; Set-DoubleBuffered $cloudBtn
$cloudBtn.Add_MouseEnter({ $script:CloudHot = $true; $cloudBtn.Invalidate() }); $cloudBtn.Add_MouseLeave({ $script:CloudHot = $false; $cloudBtn.Invalidate() })
$cloudBtn.Add_Paint({ param($s, $e) $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
  $id = $script:Primary; $rgb = if ($id -and $script:CloudCatalog[$id]) { $script:CloudCatalog[$id].color } else { @(130, 130, 140) }; $base = [Drawing.Color]::FromArgb($rgb[0], $rgb[1], $rgb[2])
  $p = Card-Path 9 6 ($s.Width - 14) ($s.Height - 13) 8
  $lg = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.RectangleF(0, 0, $s.Width, $s.Height)), $(if ($script:CloudHot) { [Drawing.Color]::FromArgb(84, 88, 102) } else { [Drawing.Color]::FromArgb(64, 68, 78) }), [Drawing.Color]::FromArgb(40, 42, 48), 90); $g.FillPath($lg, $p); $lg.Dispose()
  $bp = New-Object Drawing.Pen([Drawing.Color]::FromArgb($(if ($script:CloudHot) { 255 } else { 170 }), $base), 1.5); $g.DrawPath($bp, $p); $bp.Dispose(); $p.Dispose()
  $ic = New-Object Drawing.Font('Segoe MDL2 Assets', 11); $ib = New-Object Drawing.SolidBrush($base); $g.DrawString([string][char]0xE753, $ic, $ib, 17, ($s.Height / 2 - 9)); $ib.Dispose(); $ic.Dispose()
  $st = if ($id -and $id -ne 'none' -and $script:CloudCatalog[$id]) { Get-CloudStatus $id } else { $null }
  $txt = if ($st) { "$($st.name) - $($st.state)" } else { 'Online backup: none' }
  $dot = if (-not $st) { [Drawing.Color]::FromArgb(110, 112, 120) } elseif ($st.state -match 'not') { [Drawing.Color]::FromArgb(255, 150, 110) } else { [Drawing.Color]::FromArgb(120, 210, 140) }
  $db = New-Object Drawing.SolidBrush($dot); $g.FillEllipse($db, 42, ($s.Height / 2 - 4), 8, 8); $db.Dispose()
  $tb = New-Object Drawing.SolidBrush($fg); $sf = New-Object Drawing.StringFormat; $sf.LineAlignment = 'Center'; $sf.Trimming = 'EllipsisCharacter'; $sf.FormatFlags = 'NoWrap'
  $g.DrawString($txt, $hdrFont, $tb, (New-Object Drawing.RectangleF(56, 0, ($s.Width - 86), $s.Height)), $sf); $tb.Dispose(); $sf.Dispose()
  $ab = New-Object Drawing.SolidBrush($dim); $af = New-Object Drawing.Font('Segoe MDL2 Assets', 7.5); $g.DrawString([string][char]0xE70E, $af, $ab, ($s.Width - 26), ($s.Height / 2 - 6)); $ab.Dispose(); $af.Dispose() })
function Show-CloudMenu {
  $m = New-Object Windows.Forms.ContextMenuStrip; $m.Renderer = New-Object Windows.Forms.ToolStripProfessionalRenderer((New-Object OmDarkColors)); $m.ShowImageMargin = $true; $m.ForeColor = $fg
  $h = $m.Items.Add('Online backup - pick one for the flow map; all checked ones are monitored'); $h.Enabled = $false
  [void]$m.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
  foreach ($kind in 'backup', 'sync') {
    $hd = $m.Items.Add($(if ($kind -eq 'backup') { 'BACKUP SERVICES  (whole-PC, offsite)' } else { 'CLOUD DRIVES  (sync a folder)' })); $hd.Enabled = $false
    foreach ($id in @($script:CloudCatalog.Keys | Where-Object { $script:CloudCatalog[$_].kind -eq $kind })) { $cat = $script:CloudCatalog[$id]; $st = Get-CloudStatus $id
      $it = New-Object Windows.Forms.ToolStripMenuItem("$($cat.name)    ($($st.state)$(if ($st.linkedOn) { ', linked' }))"); $it.Tag = $id; $it.Checked = ($script:Primary -eq $id)
      $bmp = New-Object Drawing.Bitmap(16, 16); $gg = [Drawing.Graphics]::FromImage($bmp); $gg.SmoothingMode = 'AntiAlias'; $cb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb($cat.color[0], $cat.color[1], $cat.color[2])); $gg.FillEllipse($cb, 3, 3, 10, 10); $cb.Dispose(); $gg.Dispose(); $it.Image = $bmp
      if (-not $st.installed -and -not $st.running) { $it.ForeColor = $dim }
      $a = $it.DropDownItems.Add('Show on the flow map'); $a.Tag = $id; $a.Add_Click({ param($s) Set-PrimaryCloud $s.Tag })
      $mon = New-Object Windows.Forms.ToolStripMenuItem('Monitor'); $mon.Tag = $id; $mon.Checked = [bool]($script:Cloud[$id] -and $script:Cloud[$id].monitor); [void]$it.DropDownItems.Add($mon)
      $mon.Add_Click({ param($s) $i = $s.Tag; if (-not $script:Cloud[$i]) { $script:Cloud[$i] = @{ monitor = $false; folder = ''; linkedOn = '' } }; $script:Cloud[$i].monitor = -not $script:Cloud[$i].monitor; Save-Settings; Start-CloudWatchers })
      $a = $it.DropDownItems.Add('Link account (opens its sign-in page)...'); $a.Tag = $id; $a.Add_Click({ param($s) Link-CloudAccount $s.Tag })
      if ($kind -eq 'sync') { $a = $it.DropDownItems.Add($(if ($st.folder) { "Synced folder: $($st.folder)" } else { 'Choose synced folder...' })); $a.Tag = $id; $a.Add_Click({ param($s) Pick-CloudFolder $s.Tag })
        if ($st.folder) { $a = $it.DropDownItems.Add('Open synced folder'); $a.Tag = $st.folder; $a.Add_Click({ param($s) Start-Process explorer.exe "`"$($s.Tag)`"" }) } }
      if ($st.stats -and $st.stats.changes) { $a = $it.DropDownItems.Add(('{0:N0} changes seen, last {1}' -f $st.stats.changes, (Fmt-Ago $st.stats.last))); $a.Enabled = $false }
      if (-not $st.installed) { $a = $it.DropDownItems.Add("Get the $($cat.name) app..."); $a.Tag = $cat.get; $a.Add_Click({ param($s) Start-Process $s.Tag }) }
      [void]$m.Items.Add($it) }
    [void]$m.Items.Add((New-Object Windows.Forms.ToolStripSeparator)) }
  $n = New-Object Windows.Forms.ToolStripMenuItem('None - hide the online backup from the flow map'); $n.Checked = ($script:Primary -eq 'none'); $n.Add_Click({ Set-PrimaryCloud 'none' }); [void]$m.Items.Add($n)
  $r = $m.Items.Add('Detect again'); $r.Add_Click({ $script:ProcAt = [datetime]::MinValue; Start-CloudWatchers; $cloudBtn.Invalidate(); $status.Text = 'Online backup services re-detected' })
  foreach ($i in $m.Items) { if ($i -is [Windows.Forms.ToolStripMenuItem]) { foreach ($d in $i.DropDownItems) { $d.ForeColor = $fg } } }
  $m.Show($cloudBtn, (New-Object Drawing.Point(8, 0)), [Windows.Forms.ToolStripDropDownDirection]::AboveRight) }
$cloudBtn.Add_Click({ Show-CloudMenu })
$taskbar.Controls.Add($cloudBtn); $tbItems.BringToFront()

# ---------- widget: files ----------
$fw = New-Object Windows.Forms.TableLayoutPanel; $fw.RowCount = 3; $fw.ColumnCount = 1
[void]$fw.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 45))); [void]$fw.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 55))); [void]$fw.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize')))
$tree = Style (New-Object Windows.Forms.TreeView); $tree.Dock = 'Fill'; $tree.HideSelection = $false; $tree.BorderStyle = 'None'
foreach ($d in $script:Letters) { if (Test-Path "${d}:\") { $n = $tree.Nodes.Add("${d}:\", "${d}:\"); $n.Tag = "${d}:\"; [void]$n.Nodes.Add('...') } }
$tree.Add_BeforeExpand({ param($s, $e)
  $n = $e.Node; if ($n.Nodes.Count -eq 1 -and $n.Nodes[0].Text -eq '...') { $n.Nodes.Clear()
    try { foreach ($dir in [IO.Directory]::GetDirectories($n.Tag) | Sort-Object) { $name = [IO.Path]::GetFileName($dir); if ($name -match '^\$|^System Volume Information$') { continue }
      $c = $n.Nodes.Add($name); $c.Tag = $dir; try { if ([IO.Directory]::EnumerateDirectories($dir).GetEnumerator().MoveNext()) { [void]$c.Nodes.Add('...') } } catch {} } } catch {} } })
$files = Style (New-Object Windows.Forms.ListView); $files.Dock = 'Fill'; $files.View = 'Details'; $files.FullRowSelect = $true; $files.BorderStyle = 'None'
[void]$files.Columns.Add('Name', 230); [void]$files.Columns.Add('Size', 80, 'Right'); [void]$files.Columns.Add('Modified', 120)
$tree.Add_AfterSelect({ param($s, $e)
  $files.BeginUpdate(); $files.Items.Clear(); $p = $e.Node.Tag
  try { $i = 0; foreach ($f in (New-Object IO.DirectoryInfo($p)).EnumerateFileSystemInfos()) { if (++$i -gt 3000) { break }
      $it = New-Object Windows.Forms.ListViewItem($f.Name); $it.Tag = $f.FullName
      if ($f -is [IO.DirectoryInfo]) { [void]$it.SubItems.Add('<folder>'); $it.ForeColor = $accent } else { [void]$it.SubItems.Add((Fmt-Bytes $f.Length)) }
      [void]$it.SubItems.Add($f.LastWriteTime.ToString('yyyy-MM-dd HH:mm')); [void]$files.Items.Add($it) } } catch {}
  $files.EndUpdate() })
$files.Add_DoubleClick({ $sel = $files.SelectedItems; if ($sel.Count -eq 1 -and (Test-Path -LiteralPath $sel[0].Tag -PathType Container)) {
    $target = $sel[0].Tag; $node = $tree.SelectedNode; $node.Expand(); foreach ($c in $node.Nodes) { if ($c.Tag -eq $target) { $tree.SelectedNode = $c; break } } } })
$btns = New-Object Windows.Forms.FlowLayoutPanel; $btns.AutoSize = $true; $btns.Dock = 'Fill'
$send = New-Button 'Copy paths'; $send.BackColor = [Drawing.Color]::FromArgb(40, 90, 150)
$open = New-Button 'Open in Explorer'
$send.Add_Click({
  # copies the selection as a list (handy for an AI assistant, a script or a ticket) and saves it to selection.txt
  $paths = @($files.SelectedItems | ForEach-Object { $_.Tag }); if (-not $paths.Count -and $tree.SelectedNode) { $paths = @($tree.SelectedNode.Tag) }
  if (-not $paths.Count) { return }
  $text = "Selected in ${script:AppName}:`r`n" + (($paths | ForEach-Object { "- $_" }) -join "`r`n")
  Set-Content (Join-Path $script:AppHome 'selection.txt') $text -Encoding UTF8; [Windows.Forms.Clipboard]::SetText($text)
  $status.Text = "Copied $($paths.Count) path(s) to the clipboard (also saved to selection.txt)" })
$open.Add_Click({ $p = if ($files.SelectedItems.Count) { $files.SelectedItems[0].Tag } elseif ($tree.SelectedNode) { $tree.SelectedNode.Tag }; if ($p) { Start-Process explorer.exe "/select,`"$p`"" } })
$btns.Controls.AddRange(@($send, $open))
$fw.Controls.Add($tree, 0, 0); $fw.Controls.Add($files, 0, 1); $fw.Controls.Add($btns, 0, 2)
[void](New-Widget 'files' 'Files' $fw)

# ---------- widget: current job ----------
$job = New-Object Windows.Forms.TableLayoutPanel; $job.ColumnCount = 1; $job.RowCount = 4
$jobName = New-Label 'No job running' $bold
$bar = New-Object Windows.Forms.ProgressBar; $bar.Dock = 'Fill'; $bar.Height = 26; $bar.Maximum = 1000; $bar.Margin = '0,6,0,6'
$jobEta = New-Label '' $null
$jobText = New-Label '' $null; $jobText.ForeColor = $dim
$job.Controls.AddRange(@($jobName, $bar, $jobEta, $jobText))
[void](New-Widget 'job' 'Current job' $job)

# ---------- widget: jobs ----------
$jobs = Style (New-Object Windows.Forms.ListView); $jobs.View = 'Details'; $jobs.FullRowSelect = $true; $jobs.BorderStyle = 'None'
[void]$jobs.Columns.Add('Job', 170); [void]$jobs.Columns.Add('Progress', 70, 'Right'); [void]$jobs.Columns.Add('Updated', 80); [void]$jobs.Columns.Add('Status', 600)
[void](New-Widget 'jobs' 'Jobs' $jobs)

# ---------- widget: drives ----------
$drives = New-Object Windows.Forms.TableLayoutPanel; $drives.ColumnCount = 3
[void]$drives.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize'))); [void]$drives.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('Percent', 100))); [void]$drives.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle('AutoSize')))
$script:DriveBars = @{}
foreach ($d in $script:Letters) { $v = Get-Volume -DriveLetter $d -ErrorAction SilentlyContinue; if (-not $v) { continue }
  $lab = New-Label ("{0}:  {1}" -f $d, $(if ($v.FileSystemLabel) { $v.FileSystemLabel } else { 'Local disk' })) $null; $lab.Margin = '0,6,6,0'
  $pb = New-Object Windows.Forms.ProgressBar; $pb.Dock = 'Top'; $pb.Maximum = 1000; $pb.Height = 18; $pb.Margin = '4,6,4,4'
  $free = New-Label '' $null; $free.ForeColor = $dim; $free.Margin = '6,6,0,0'
  $lab.Tag = $d; $pb.Tag = $d; $free.Tag = $d; $drives.Controls.AddRange(@($lab, $pb, $free)); $script:DriveBars[$d] = @($pb, $free) }
[void](New-Widget 'drives' 'Drives' $drives)

# ---------- widget: backups (File History + Backblaze) ----------
$bk = New-Object Windows.Forms.TableLayoutPanel; $bk.ColumnCount = 1; $bk.RowCount = 8; $bk.AutoScroll = $true
function New-Bar { $b = New-Object Windows.Forms.ProgressBar; $b.Dock = 'Top'; $b.Height = 16; $b.Maximum = 1000; $b.Margin = '0,2,0,4'; $b }
$fhTitle = New-Label 'File History' $hdrFont; $fhBar = New-Bar; $fhLine1 = New-Label '' $null; $fhLine2 = New-Label '' $null; $fhLine2.ForeColor = $dim
$bzTitle = New-Label 'Backblaze  (offsite)' $hdrFont; $bzTitle.Margin = '3,12,3,0'; $bzBar = New-Bar; $bzLine1 = New-Label '' $null; $bzLine2 = New-Label '' $null; $bzLine2.ForeColor = $dim
$bk.Controls.AddRange(@($fhTitle, $fhBar, $fhLine1, $fhLine2, $bzTitle, $bzBar, $bzLine1, $bzLine2))
[void](New-Widget 'backups' 'Backups' $bk)

# File History's "protected up to" time comes from its COM interface (fhcfg); everything else from its own Config1.xml
$script:FhReady = $false
try { Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices;
namespace BPFH {
  [ComImport, Guid("6A5FEA5B-BF8F-4EE5-B8C3-44D8A0D7331C"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IFhConfigMgr { [PreserveSig] int LoadConfiguration(); void m1(); void m2(); void m3(); void m4(); void m5(); void m6();
    [PreserveSig] int GetBackupStatus(out int status); void m8(); void m9(); void m10(); void m11(); void m12();
    [PreserveSig] int QueryProtectionStatus(out uint state, [MarshalAs(UnmanagedType.BStr)] out string until); }
  [ComImport, Guid("ED43BB3C-09E9-498a-9DF6-2177244C6DB4")] class FhConfigMgr {}
  public static class Q { public static string Until() { var fh = (IFhConfigMgr)new FhConfigMgr(); if (fh.LoadConfiguration() != 0) return null;
      uint st; string until; return fh.QueryProtectionStatus(out st, out until) == 0 ? until : null; } }
}
"@; $script:FhReady = $true } catch {}
$script:Fh = $null; $script:Alerts = [ordered]@{}
function Get-FhInfo {
  $cfg = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\FileHistory\Configuration\Config1.xml'
  if (-not (Test-Path $cfg)) { return @{ configured = $false } }
  $x = [xml](Get-Content $cfg -Raw); $c = $x.DataProtectionUserConfig
  $folders = @($c.Library | ForEach-Object { $_.Folder }) + @($c.UserFolder) | Where-Object { $_ } | Select-Object -Unique
  $excl = @($c.FolderExclude)
  $folders = @($folders | Where-Object { $f = $_; -not ($excl | Where-Object { $f -like "$_*" }) })
  $tUrl = [string]$c.Target.TargetUrl; $tRoot = if ($tUrl) { Join-Path $tUrl ('FileHistory\' + (Split-Path (Split-Path ([string]$c.Target.TargetConfigPath1)))) }
  $last = @($c.LocalCatalogPath1, $c.LocalCatalogPath2 | Where-Object { $_ -and (Test-Path $_) } | ForEach-Object { (Get-Item $_).LastWriteTime }) | Sort-Object -Descending | Select-Object -First 1
  $tcat = if ($tRoot) { Join-Path $tRoot 'Configuration' }; $tLast = $null
  if ($tcat -and (Test-Path $tcat)) { $tLast = Get-ChildItem $tcat -Filter 'Catalog*.edb' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty LastWriteTime }
  @{ configured = $true; enabled = ([string]$c.DPStatus -eq 'ENABLED'); target = $tUrl; targetName = [string]$c.Target.TargetName; targetRoot = $tRoot
     targetLetter = $(if ($tUrl -match '^([A-Za-z]):') { $Matches[1].ToUpper() }); everySec = [int]$c.DPFrequency; folders = $folders; excl = $excl
     sourceLetters = @($folders | Where-Object { $_ -match '^([A-Za-z]):' } | ForEach-Object { $_.Substring(0, 1).ToUpper() } | Select-Object -Unique)
     lastActivity = $(if ($tLast -and (-not $last -or $tLast -gt $last)) { $tLast } else { $last }); targetPresent = [bool]($tUrl -and (Test-Path $tUrl)) } }
$script:BzSamples = New-Object Collections.Generic.List[object]
function Fmt-Span($sec) { $t = [TimeSpan]::FromSeconds($sec); if ($t.TotalDays -ge 1) { '{0}d {1}h' -f [int][math]::Floor($t.TotalDays), $t.Hours } elseif ($t.TotalHours -ge 1) { '{0}h {1}m' -f [int][math]::Floor($t.TotalHours), $t.Minutes } else { '{0}m' -f [math]::Max(1, $t.Minutes) } }
function Fmt-Ago($t) { if (-not $t) { 'never' } else { $s = ((Get-Date) - $t).TotalSeconds; if ($s -lt 90) { 'just now' } else { (Fmt-Span $s) + ' ago' } } }
function Update-Backups {
  # ----- File History -----
  try { $fh = Get-FhInfo; $script:Fh = $fh
    if (-not $fh.configured) { $fhTitle.Text = 'File History'; $fhBar.Value = 0; $fhLine1.Text = 'Not set up on this PC. Settings > Update & Security > Backup turns it on.'; $fhLine2.Text = ''; $script:Alerts.Remove('fh') }
    else {
      $fhTitle.Text = 'File History  (to {0})' -f $(if ($fh.targetName) { $fh.targetName } else { $fh.target })
      $ageH = if ($fh.lastActivity) { ((Get-Date) - $fh.lastActivity).TotalHours } else { 1e9 }; $limit = [double]$script:Settings.alertFileHistoryHours
      $fhBar.Value = [int](1000 * [math]::Max(0, [math]::Min(1, 1 - $ageH / $limit)))   # full right after a backup, empty when overdue
      $fhLine1.Text = '{0} - last backup activity {1} - runs every {2}' -f $(if ($fh.enabled) { 'On' } else { 'OFF' }), (Fmt-Ago $fh.lastActivity), (Fmt-Span $fh.everySec)
      $u = if ($script:FhReady) { try { [BPFH.Q]::Until() -replace '[^\x20-\x7E]', '' } catch { $null } }
      $fhLine2.Text = ('{0} folders protected{1}{2}' -f $fh.folders.Count, $(if ($u) { " - protected up to $u" } else { '' }), $(if (-not $fh.targetPresent) { ' - BACKUP DRIVE NOT CONNECTED' } else { '' }))
      if (-not $fh.enabled) { $script:Alerts['fh'] = 'File History is turned off' }
      elseif (-not $fh.targetPresent) { $script:Alerts['fh'] = 'File History backup drive is not connected' }
      elseif ($ageH -gt $limit) { $script:Alerts['fh'] = 'File History has not backed up for ' + (Fmt-Span ($ageH * 3600)) }
      else { $script:Alerts.Remove('fh') } } } catch { $fhLine1.Text = 'File History status unavailable: ' + $_.Exception.Message }
  # ----- Backblaze: totals and remaining from its own report files -----
  $r = 'C:\ProgramData\Backblaze\bzdata'
  if (-not (Test-Path "$r\bzreports")) { $bzBar.Value = 0; $bzLine1.Text = 'Backblaze is not installed (optional - any offsite backup works alongside).'; $bzLine2.Text = ''; $script:Bz = $null; return }
  try {
    $tot = [xml](Get-Content "$r\bzreports\bzstat_totalbackup.xml" -Raw); $rem = [xml](Get-Content "$r\bzreports\bzstat_remainingbackup.xml" -Raw); $ov = [xml](Get-Content "$r\overviewstatus.xml" -Raw)
    $tb = [double]$tot.contents.totals.totnumbytesforbackup; $rb = [double]$rem.contents.remaining.remainingnumbytesforbackup; $rf = [double]$rem.contents.remaining.remainingnumfilesforbackup
    if ($tb -gt 0) { $bzBar.Value = [int](1000 * [math]::Max(0.0, ($tb - $rb)) / $tb) }
    $now = Get-Date; if (-not $script:BzSamples.Count -or $script:BzSamples[$script:BzSamples.Count - 1].b -ne $rb) { $script:BzSamples.Add(@{ t = $now; b = $rb }) }
    while ($script:BzSamples.Count -gt 2 -and ($now - $script:BzSamples[0].t).TotalMinutes -gt 30) { $script:BzSamples.RemoveAt(0) }
    $rate = 0; if ($script:BzSamples.Count -ge 2) { $f = $script:BzSamples[0]; $dt = ($now - $f.t).TotalSeconds; if ($dt -gt 30 -and $f.b -gt $rb) { $rate = ($f.b - $rb) / $dt } }
    $state = $ov.status.bztransmit.cur_state; $cur = $ov.status.bztransmit.current_file_fullpath
    $bzLine1.Text = '{0:N1}% uploaded - {1} in {2:N0} files left{3}' -f (100 * ($tb - $rb) / [math]::Max(1.0, $tb)), (Fmt-Bytes $rb), $rf, $(if ($rate -gt 0) { ' - {0}/s, about {1} left' -f (Fmt-Bytes $rate), (Fmt-Span ($rb / $rate)) } else { '' })
    $vols = ([xml](Get-Content "$r\bzvolumes.xml" -Raw)).contents.bzvolume
    $per = foreach ($v in $rem.contents.bzvolume) { $vx = $vols | Where-Object { $_.bzVolumeGuid -eq $v.bzVolumeGuid } | Select-Object -First 1
      $lt = if ($vx) { [char][Convert]::ToInt32($vx.mountPointPathHex.Substring(0, 2), 16) } else { '?' }
      '{0}: {1}' -f $lt, (Fmt-Bytes ([double]$v.pervol_remaining_files_numbytes)) }
    $ok = 0; $fail = 0; try { $us = [xml](Get-Content "$r\bzreports\bzstat_upload_success.xml" -Raw); $last = @($us.upload_success_history.one_upload_success_stat)[-1]; $ok = [int]$last.num_upload_success; $fail = [int]$last.num_upload_fail_UnknownReason } catch {}
    $script:Bz = @{ state = $state; drive = $(if ($cur -match '^([A-Za-z]):') { $Matches[1].ToUpper() }); pct = 100 * ($tb - $rb) / [math]::Max(1.0, $tb); left = $rb; leftFiles = $rf; total = $tb
      rate = $rate; current = $cur; perDrive = @($per); okToday = $ok; failToday = $fail }
    $bzLine2.Text = ($(if ($state -eq 'transmitting') { 'Uploading ' + [IO.Path]::GetFileName($cur) } else { "State: $state" })) + "`r`nLeft per drive: " + ($per -join '   ')
    $hb = Join-Path $r 'bzreports\bzserv_heartbeat.txt'; $hbAge = if (Test-Path $hb) { ((Get-Date) - (Get-Item $hb).LastWriteTime).TotalHours } else { 1e9 }
    if ($hbAge -gt [double]$script:Settings.alertBackblazeHours) { $script:Alerts['bz'] = 'Backblaze has not checked in for ' + (Fmt-Span ($hbAge * 3600)) } else { $script:Alerts.Remove('bz') }
  } catch { $bzLine1.Text = 'Backblaze status unavailable: ' + $_.Exception.Message } }
# ---------- widget: activity (disk and network, with history graphs) ----------
$act = New-Object Windows.Forms.Panel; $act.BackColor = $panel; Set-DoubleBuffered $act
$script:Perf = [ordered]@{}; $script:Hist = @{}; $script:ActRows = @()
try { foreach ($inst in (New-Object Diagnostics.PerformanceCounterCategory('PhysicalDisk')).GetInstanceNames() | Sort-Object { $_.Split(' ')[-1] }) { if ($inst -eq '_Total') { continue }
    foreach ($l in ($inst.Split(' ') | Where-Object { $_ -match '^[A-Z]:$' })) { $script:Perf[$l] = @{
        r = New-Object Diagnostics.PerformanceCounter('PhysicalDisk', 'Disk Read Bytes/sec', $inst); w = New-Object Diagnostics.PerformanceCounter('PhysicalDisk', 'Disk Write Bytes/sec', $inst)
        idle = New-Object Diagnostics.PerformanceCounter('PhysicalDisk', '% Idle Time', $inst) } } }
  $script:Net = @(foreach ($inst in (New-Object Diagnostics.PerformanceCounterCategory('Network Interface')).GetInstanceNames()) { @{ up = New-Object Diagnostics.PerformanceCounter('Network Interface', 'Bytes Sent/sec', $inst); down = New-Object Diagnostics.PerformanceCounter('Network Interface', 'Bytes Received/sec', $inst) } })
  foreach ($p in $script:Perf.Values) { [void]$p.r.NextValue(); [void]$p.w.NextValue(); [void]$p.idle.NextValue() }; foreach ($n in $script:Net) { [void]$n.up.NextValue(); [void]$n.down.NextValue() }
} catch {}
$script:DriveKind = @{}; try { foreach ($pd in Get-PhysicalDisk) { foreach ($pt in Get-Partition -DiskNumber $pd.DeviceId -ErrorAction SilentlyContinue | Where-Object DriveLetter) { $script:DriveKind["$($pt.DriveLetter):"] = "$($pd.MediaType) $($pd.BusType)" } } } catch {}
function Add-Hist($k, [double]$v) { if (-not $script:Hist[$k]) { $script:Hist[$k] = New-Object Collections.Generic.List[double] }; $h = $script:Hist[$k]; $h.Add($v); while ($h.Count -gt 180) { $h.RemoveAt(0) } }
$script:Moved = @{}; $script:Peak = @{}; $script:LastSample = Get-Date; $script:OpenedAt = Get-Date
function Update-Activity {
  $now = Get-Date; $dt = ($now - $script:LastSample).TotalSeconds; $script:LastSample = $now
  $rows = @()
  foreach ($k in $script:Perf.Keys) { $p = $script:Perf[$k]; $rd = $p.r.NextValue(); $wr = $p.w.NextValue(); $busy = [math]::Min(100, [math]::Max(0, 100 - $p.idle.NextValue()))
    Add-Hist $k $busy; $script:DStat[$k.Substring(0, 1)] = @{ rd = $rd; wr = $wr; busy = $busy }
    $l1 = $k.Substring(0, 1); if (-not $script:Moved[$l1]) { $script:Moved[$l1] = @{ rd = 0.0; wr = 0.0 }; $script:Peak[$l1] = @{ rd = 0.0; wr = 0.0 } }
    $script:Moved[$l1].rd += $rd * $dt; $script:Moved[$l1].wr += $wr * $dt; $script:Peak[$l1].rd = [math]::Max($script:Peak[$l1].rd, $rd); $script:Peak[$l1].wr = [math]::Max($script:Peak[$l1].wr, $wr)
    $rows += @{ key = $k; label = "$k  $($script:DriveKind[$k])"; text = 'read {0}/s   write {1}/s   busy {2:N0}%' -f (Fmt-Bytes $rd), (Fmt-Bytes $wr), $busy; max = 100; color = $accent } }
  if ($script:Net) { $up = 0; $dn = 0; foreach ($n in $script:Net) { $up += $n.up.NextValue(); $dn += $n.down.NextValue() }
    Add-Hist 'net' ($up * 8 / 1e6); $script:NetUp = $up
    $rows += @{ key = 'net'; label = 'Network'; text = 'up {0:N1} Mbit/s   down {1:N1} Mbit/s' -f ($up * 8 / 1e6), ($dn * 8 / 1e6); max = 10; color = [Drawing.Color]::FromArgb(120, 210, 140) } }
  $script:ActRows = $rows; $act.Invalidate() }
$act.Add_Paint({ param($s, $e)
  $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'; $rows = $script:ActRows; if (-not $rows.Count) { return }
  $fgB = New-Object Drawing.SolidBrush($fg); $dimB = New-Object Drawing.SolidBrush($dim); $gridP = New-Object Drawing.Pen([Drawing.Color]::FromArgb(70, 72, 78))
  $W = $s.ClientSize.Width; $rh = [math]::Max(34, [int]($s.ClientSize.Height / $rows.Count)); $tw = [math]::Min(330, [int]($W * 0.5)); $y = 0
  foreach ($r in $rows) {
    $g.DrawString($r.label, $hdrFont, $fgB, 0, $y + 2); $g.DrawString($r.text, $font, $dimB, 0, $y + 20)
    $x0 = $tw + 8; $gw = $W - $x0 - 4; $gh = $rh - 10; $top = $y + 4
    if ($gw -gt 40) { $g.DrawRectangle($gridP, $x0, $top, $gw, $gh)
      $h = $script:Hist[$r.key]; if ($h -and $h.Count -gt 1) { $mx = [math]::Max($r.max, ($h | Measure-Object -Maximum).Maximum)
        $pts = New-Object 'Collections.Generic.List[Drawing.PointF]'; $n = 180; $step = $gw / ($n - 1); $start = $n - $h.Count
        for ($i = 0; $i -lt $h.Count; $i++) { $pts.Add((New-Object Drawing.PointF(($x0 + ($start + $i) * $step), ($top + $gh - ($h[$i] / $mx) * ($gh - 2))))) }
        $pen = New-Object Drawing.Pen($r.color, 1.6); $g.DrawLines($pen, $pts.ToArray()); $pen.Dispose()
        $g.DrawString($(if ($r.key -eq 'net') { 'peak {0:N0} Mbit/s, last 3 min' -f $mx } else { 'busy %, last 3 min' }), $font, $dimB, $x0 + 4, $top + 1) } }
    $y += $rh }
  $fgB.Dispose(); $dimB.Dispose(); $gridP.Dispose() })
$act.Add_Resize({ $act.Invalidate() })
[void](New-Widget 'activity' 'Activity' $act)

# ---------- widget: live log ----------
$lw = New-Object Windows.Forms.TableLayoutPanel; $lw.RowCount = 2; $lw.ColumnCount = 1
[void]$lw.RowStyles.Add((New-Object Windows.Forms.RowStyle('Percent', 100))); [void]$lw.RowStyles.Add((New-Object Windows.Forms.RowStyle('AutoSize')))
$log = Style (New-Object Windows.Forms.ListView); $log.Dock = 'Fill'; $log.View = 'Details'; $log.FullRowSelect = $true; $log.BorderStyle = 'None'; $log.Font = $mono
[void]$log.Columns.Add('Time', 70); [void]$log.Columns.Add('Log', 120); [void]$log.Columns.Add('Action', 120); [void]$log.Columns.Add('From', 420); [void]$log.Columns.Add('To / detail', 420)
$foot = New-Object Windows.Forms.FlowLayoutPanel; $foot.AutoSize = $true; $foot.Dock = 'Fill'
$follow = New-Object Windows.Forms.CheckBox; $follow.Text = 'Follow new entries'; $follow.Checked = $true; $follow.AutoSize = $true; $follow.ForeColor = $fg
$onlyErr = New-Object Windows.Forms.CheckBox; $onlyErr.Text = 'Errors only'; $onlyErr.AutoSize = $true; $onlyErr.ForeColor = $fg
$foot.Controls.AddRange(@($follow, $onlyErr))
$lw.Controls.Add($log, 0, 0); $lw.Controls.Add($foot, 0, 1)
[void](New-Widget 'log' 'Live file operations' $lw)


# ---------- updates ----------
function Color-For($act) {
  if ($act -match 'error|differs') { return [Drawing.Color]::FromArgb(255, 110, 110) }
  if ($act -match 'remove|delete|recycle|REMOVED') { return [Drawing.Color]::FromArgb(255, 180, 90) }
  if ($act -match 'hold') { return $dim }
  if ($act -match 'copy') { return [Drawing.Color]::FromArgb(120, 210, 140) }
  if ($act -match 'move') { return $fg }
  return [Drawing.Color]::FromArgb(180, 180, 230) }

function Read-NewLines($name) {
  $path = if ([IO.Path]::IsPathRooted($name)) { $name } else { Join-Path $script:Root $name }; if (-not (Test-Path -LiteralPath $path)) { return @() }
  $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite, Delete')
  try {
    $len = $fs.Length
    if (-not $script:Pos.ContainsKey($name) -or $len -lt $script:Pos[$name]) { $script:Pos[$name] = [math]::Max(0, $len - 16KB); $script:Partial[$name] = ''; $skipFirst = $script:Pos[$name] -gt 0 } else { $skipFirst = $false }
    if ($len -eq $script:Pos[$name]) { return @() }
    $fs.Position = $script:Pos[$name]; $buf = New-Object byte[] ([math]::Min($len - $script:Pos[$name], 4MB)); $n = $fs.Read($buf, 0, $buf.Length); $script:Pos[$name] += $n
    $text = $script:Partial[$name] + [Text.Encoding]::UTF8.GetString($buf, 0, $n)
    $cut = $text.LastIndexOf("`n"); if ($cut -lt 0) { $script:Partial[$name] = $text; return @() }
    $script:Partial[$name] = $text.Substring($cut + 1)
    $lines = $text.Substring(0, $cut).Split("`n") | ForEach-Object { $_.TrimEnd("`r").TrimStart([char]0xFEFF) } | Where-Object { $_ }
    if ($skipFirst) { $lines = $lines | Select-Object -Skip 1 }
    return @($lines)
  } finally { $fs.Dispose() } }

$script:Primed = @{}
function Update-Log {
  $new = New-Object Collections.Generic.List[object]
  foreach ($name in $script:Logs) { $live = $script:Primed[$name]; $script:Primed[$name] = $true; foreach ($l in (Read-NewLines $name)) {
      $c = $l.Split("`t")
      if ($c[0] -match '^(status|act|action)$') { continue }   # header row
      if ($c.Count -ge 3) { $row = @($c[0], $c[1], $c[2]) }
      elseif ($c.Count -eq 2) { $row = @($c[0], $c[1], '') } else { $row = @('log', $l, '') }
      $new.Add(@([IO.Path]::GetFileName($name), $row, $(if ([IO.Path]::IsPathRooted($name)) { $name } else { Join-Path $script:Root $name })))
      if (-not $live) { continue }   # flow map: only entries that arrive while the monitor is open (not history read at startup)
      $sd = if ($row[1] -match '^([A-Za-z]):') { $Matches[1].ToUpper() }; $dd = if ($row[2] -match '^([A-Za-z]):') { $Matches[1].ToUpper() }
      if ($row[0] -match 'move|copy|restore' -and $sd -and $dd -and $sd -ne $dd) { Add-Flow $sd $dd $(if ($row[0] -match 'copy') { 'copying' } else { 'moving' }) $(if ($row[0] -match 'copy') { [Drawing.Color]::FromArgb(120, 210, 140) } else { [Drawing.Color]::FromArgb(90, 170, 255) }) }
      elseif ($row[0] -match 'remove|delete|REMOVED' -and $sd) { $script:DelPulse[$sd] = Get-Date } } }
  if (-not $new.Count) { return }
  $take = if ($new.Count -gt 400) { $new.GetRange($new.Count - 400, 400) } else { $new }
  foreach ($x in $new) { $a = $x[1][0]; if (-not $script:Counts[$a]) { $script:Counts[$a] = 0 }; $script:Counts[$a]++ }
  $log.BeginUpdate()
  foreach ($x in $take) { $row = $x[1]; if ($onlyErr.Checked -and $row[0] -notmatch 'error') { continue }
    $it = New-Object Windows.Forms.ListViewItem((Get-Date).ToString('HH:mm:ss')); [void]$it.SubItems.Add($x[0]); [void]$it.SubItems.Add($row[0]); [void]$it.SubItems.Add($row[1]); [void]$it.SubItems.Add($row[2])
    $it.ForeColor = Color-For $row[0]; $it.Tag = $x[2]; [void]$log.Items.Add($it) }
  while ($log.Items.Count -gt 3000) { $log.Items.RemoveAt(0) }
  $log.EndUpdate()
  if ($follow.Checked -and $log.Items.Count) { $log.EnsureVisible($log.Items.Count - 1) }
  $status.Text = 'Since opened: ' + (($script:Counts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 6 | ForEach-Object { "$($_.Key) $($_.Value)" }) -join ' | ') }

function Update-Jobs {
  $all = @(foreach ($jf in @($script:Settings.jobFolders)) { if ($jf -and (Test-Path -LiteralPath $jf)) { Get-ChildItem -LiteralPath $jf -Filter '*-progress.txt' -ErrorAction SilentlyContinue } }) | Sort-Object LastWriteTime -Descending
  $jobs.BeginUpdate(); $jobs.Items.Clear(); $current = $null
  foreach ($f in $all) {
    $t = (Get-Content -LiteralPath $f.FullName -Raw -ErrorAction SilentlyContinue); if (-not $t) { continue }; $t = $t.Trim().TrimStart([char]0xFEFF)
    $name = $f.BaseName -replace '-progress$', ''
    $done = $t -match '^DONE'; $pct = $null
    if ($t -match '(\d[\d,]*)\s*/\s*(\d[\d,]*)') { $a = [double]($Matches[1] -replace ',', ''); $b = [double]($Matches[2] -replace ',', ''); if ($b -gt 0) { $pct = [math]::Min(100, $a * 100 / $b) }
      $k = $f.FullName; if (-not $script:Seen[$k] -or $script:Seen[$k].a -gt $a) { $script:Seen[$k] = @{ t = Get-Date; a = $a } }
      $rate = 0; $el = ((Get-Date) - $script:Seen[$k].t).TotalSeconds; if ($el -gt 5 -and $a -gt $script:Seen[$k].a) { $rate = ($a - $script:Seen[$k].a) / $el } }
    $age = (Get-Date) - $f.LastWriteTime
    $state = if ($done) { 'done' } elseif ($age.TotalMinutes -gt 30) { 'idle' } else { 'running' }
    $it = New-Object Windows.Forms.ListViewItem($name); [void]$it.SubItems.Add($(if ($done) { '100%' } elseif ($pct -ne $null) { '{0:N0}%' -f $pct } else { '...' }))
    [void]$it.SubItems.Add($f.LastWriteTime.ToString('HH:mm:ss')); [void]$it.SubItems.Add($t); $it.Tag = $f.FullName
    $it.ForeColor = switch ($state) { 'done' { [Drawing.Color]::FromArgb(120, 210, 140) } 'idle' { $dim } default { $accent } }
    [void]$jobs.Items.Add($it)
    if (-not $current -and $state -eq 'running') { $current = @{ name = $name; text = $t; pct = $pct; rate = $rate; a = $(if ($pct -ne $null) { $a } else { 0 }); b = $(if ($pct -ne $null) { $b } else { 0 }) } }
  }
  $jobs.EndUpdate()
  if ($current) {
    $jobName.Text = $current.name; $jobText.Text = $current.text
    if ($current.pct -ne $null) { $bar.Style = 'Continuous'; $bar.Value = [int]($current.pct * 10)
      $eta = if ($current.rate -gt 0) { [TimeSpan]::FromSeconds(($current.b - $current.a) / $current.rate) } else { $null }
      $jobEta.Text = ('{0:N1}%   {1:N0} of {2:N0}' -f $current.pct, $current.a, $current.b) + $(if ($eta) { '   about {0} left   ({1:N1} items/s)' -f $(if ($eta.TotalHours -ge 1) { '{0}h {1}m' -f [int][math]::Floor($eta.TotalHours), $eta.Minutes } else { '{0}m {1}s' -f $eta.Minutes, $eta.Seconds }), $current.rate } else { '' }) }
    else { $bar.Style = 'Marquee'; $jobEta.Text = 'waiting / no item count' }
  } else { $jobName.Text = 'No job running'; $bar.Style = 'Continuous'; $bar.Value = 0; $jobEta.Text = ''; $jobText.Text = 'Jobs appear here when a tool (Tools menu) or a script reports progress - see docs\JOB_PROTOCOL.md.' } }

function Update-Drives { foreach ($d in $script:DriveBars.Keys) { $v = Get-Volume -DriveLetter $d -ErrorAction SilentlyContinue; if (-not $v) { continue }
    $used = ($v.Size - $v.SizeRemaining) / $v.Size; $script:DriveBars[$d][0].Value = [int]($used * 1000)
    $script:DriveBars[$d][1].Text = '{0} free of {1}' -f (Fmt-Bytes $v.SizeRemaining), (Fmt-Bytes $v.Size)
    $script:DFree[$d] = @{ free = $v.SizeRemaining; size = $v.Size; label = $v.FileSystemLabel } } }


# ---------- the prospector: a little wild-west miner with a sack of files ----------
$script:ShowProspector = $true; $script:Riders = @()
function Fill-Ell($g, [Drawing.Color]$c, [float]$x, [float]$y, [float]$w, [float]$h) { $b = New-Object Drawing.SolidBrush($c); $g.FillEllipse($b, $x, $y, $w, $h); $b.Dispose() }
function Draw-Prospector($g, [float]$x, [float]$y, [float]$s, [int]$face, [double]$hop, [double]$ph) {
  # local units: feet at (0,0), about 38 tall; +x is the way he walks
  $st = $g.Save(); $g.TranslateTransform($x, $y); $g.ScaleTransform($face * $s, $s)
  $air = [math]::Sin([math]::PI * $hop)                       # 0 on a ball, 1 at the top of the hop
  $squash = if ($hop -lt 0.12 -or $hop -gt 0.92) { 0.86 } else { 1.0 }; $g.ScaleTransform((2 - $squash), $squash)
  $g.RotateTransform([float](8 * $air))                       # leans forward in the air
  $ink = New-Object Drawing.Pen([Drawing.Color]::FromArgb(40, 28, 20), 0.9)
  # legs (tucked in the air, planted on landing) and boots
  $kick = 3.5 * $air; $leg = New-Object Drawing.Pen([Drawing.Color]::FromArgb(70, 90, 140), 3.2); $leg.StartCap = 'Round'; $leg.EndCap = 'Round'
  $g.DrawLine($leg, -1.5, -11, (-3.5 - $kick), (-1.5 - $kick)); $g.DrawLine($leg, 1.5, -11, (3.5 + $kick * 0.4), (-1.5 - $kick * 0.7)); $leg.Dispose()
  Fill-Ell $g ([Drawing.Color]::FromArgb(50, 32, 22)) (-6.5 - $kick) (-3 - $kick) 5 3; Fill-Ell $g ([Drawing.Color]::FromArgb(50, 32, 22)) (2 + $kick * 0.4) (-3 - $kick * 0.7) 5.5 3
  # files poking out of the sack (drawn first so the sack hides their bottoms); they jiggle with the sack's lag
  $lag = 1.8 * [math]::Sin($ph * 9 + 1.2); $sx = -13; $sy = -33 + $lag
  foreach ($fl in @(@(-5, -9, -18), @(-1, -11, 6), @(3, -8, 24))) {
    $fs = $g.Save(); $g.TranslateTransform([float]($sx + $fl[0]), [float]($sy + $fl[1])); $g.RotateTransform([float]($fl[2] + 6 * [math]::Sin($ph * 7 + $fl[0])))
    $pb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(250, 250, 245)); $g.FillRectangle($pb, -3, -4.5, 6, 9); $pb.Dispose()
    $cb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(205, 210, 220)); $g.FillPolygon($cb, @((New-Object Drawing.PointF(1.2, -4.5)), (New-Object Drawing.PointF(3, -4.5)), (New-Object Drawing.PointF(3, -2.7)))); $cb.Dispose()
    $lp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(90, 150, 230), 0.8); $g.DrawLine($lp, -2, -1.5, 1.8, -1.5); $g.DrawLine($lp, -2, 0.3, 1.8, 0.3); $g.DrawLine($lp, -2, 2.1, 0.8, 2.1); $lp.Dispose()
    $g.DrawRectangle($ink, -3, -4.5, 6, 9); $g.Restore($fs) }
  # the sack over his back shoulder, with a patch
  $sk = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.RectangleF(($sx - 8), ($sy - 4), 17, 17)), [Drawing.Color]::FromArgb(222, 186, 120), [Drawing.Color]::FromArgb(170, 130, 70), 60)
  $g.FillEllipse($sk, [float]($sx - 8), [float]($sy - 4), 17, 17); $sk.Dispose(); $g.DrawEllipse($ink, [float]($sx - 8), [float]($sy - 4), 17, 17)
  $pt = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(140, 100, 55)); $g.FillRectangle($pt, [float]($sx - 3), [float]($sy + 5), 5, 4); $pt.Dispose()
  $tie = New-Object Drawing.Pen([Drawing.Color]::FromArgb(120, 85, 45), 1.6); $g.DrawLine($tie, [float]($sx - 3), [float]($sy - 3), [float]($sx + 4), [float]($sy - 2)); $tie.Dispose()
  # body: red shirt, suspenders
  $sh = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(190, 55, 45)); $g.FillRectangle($sh, -5, -22, 10, 12); $sh.Dispose(); $g.DrawRectangle($ink, -5, -22, 10, 12)
  $su = New-Object Drawing.Pen([Drawing.Color]::FromArgb(60, 45, 30), 1.2); $g.DrawLine($su, -2.5, -22, -2.5, -10); $g.DrawLine($su, 2.5, -22, 2.5, -10); $su.Dispose()
  # arms: the back one grips the sack, the front one swings a tiny pickaxe
  $arm = New-Object Drawing.Pen([Drawing.Color]::FromArgb(190, 55, 45), 2.6); $arm.StartCap = 'Round'; $arm.EndCap = 'Round'
  $g.DrawLine($arm, -3, -20, [float]($sx + 5), [float]($sy - 1)); $sw = 3 * [math]::Sin($ph * 10); $hx = 7; $hy = -14 + $sw; $g.DrawLine($arm, 3, -20, $hx, [float]$hy); $arm.Dispose()
  $hd = New-Object Drawing.Pen([Drawing.Color]::FromArgb(130, 90, 50), 1.5); $g.DrawLine($hd, $hx, [float]$hy, ($hx + 3), [float]($hy - 9)); $hd.Dispose()
  $ax = New-Object Drawing.Pen([Drawing.Color]::FromArgb(160, 165, 175), 1.6); $g.DrawArc($ax, ($hx - 1), [float]($hy - 12), 8, 6, 200, 140); $ax.Dispose()
  # head: face, big white beard, nose, eye
  Fill-Ell $g ([Drawing.Color]::FromArgb(236, 196, 160)) -4.5 -30.5 9.5 9.5
  $bd = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(238, 238, 240)); $g.FillPie($bd, -4.5, -30.5, 11, 13, 0, 180); $g.FillEllipse($bd, -1, -22.5, 7, 5); $bd.Dispose()
  Fill-Ell $g ([Drawing.Color]::FromArgb(215, 150, 120)) 3.6 -27.5 3.2 3; Fill-Ell $g ([Drawing.Color]::FromArgb(30, 25, 20)) 1.3 -28.5 1.6 1.8
  # hat: wide brim, crown, band
  $hb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(125, 82, 42)); $g.FillEllipse($hb, -9.5, -32.5, 19, 4.5); $g.FillPie($hb, -5.5, -40, 11, 16, 180, 180); $hb.Dispose()
  $bn = New-Object Drawing.Pen([Drawing.Color]::FromArgb(55, 35, 18), 1.6); $g.DrawLine($bn, -5.2, -32.6, 5.2, -32.6); $bn.Dispose(); $g.DrawEllipse($ink, -9.5, -32.5, 19, 4.5)
  $ink.Dispose(); $g.Restore($st) }
function Draw-Rider($g, $rd, $sc) {
  # balls sit at t = phase*spd + i/n; he moves twice as fast, so he lands on the next ball every 1/(n*spd) phase
  $n = $rd.n; $spd = $rd.spd; $ph = $script:Phase + $rd.seed
  $hop = ($ph * $spd * $n) % 1.0; $tLand = ($ph * $spd * 2) % 1.0; $t = $tLand + $hop / $n * 0
  $pt = Bez $rd.p0 $rd.c1 $rd.c2 $rd.p3 $tLand; $ahead = Bez $rd.p0 $rd.c1 $rd.c2 $rd.p3 ([math]::Min(1.0, $tLand + 0.02))
  $face = if ($ahead.X -ge $pt.X) { 1 } else { -1 }
  $r = 4.5 * $sc; $air = [math]::Sin([math]::PI * $hop); $lift = 24 * $sc * $air
  # fade in and out at the ends of the path so he doesn't pop
  $edge = [math]::Min(1.0, [math]::Min($tLand, 1 - $tLand) * 12)
  $shadow = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb([int](70 * $edge * (1 - 0.6 * $air)), 0, 0, 0)); $sw = (20 - 8 * $air) * $sc
  $g.FillEllipse($shadow, [float]($pt.X - $sw / 2), [float]($pt.Y - $r * 0.4), [float]$sw, [float](3 * $sc)); $shadow.Dispose()
  if ($edge -gt 0.25) { Draw-Prospector $g $pt.X ([float]($pt.Y - $r - $lift)) ([float](1.25 * $sc * [math]::Max(0.5, $edge))) $face $hop $ph } }
# ---------- widget: flow map (drive icons + animated arrows) ----------
$flow = New-Object Windows.Forms.Panel; $flow.BackColor = [Drawing.Color]::FromArgb(30, 32, 38); Set-DoubleBuffered $flow
$script:Phase = 0.0
# Arrangement presets: node centres as fractions of the map's width and height (the legend sits below y = 0.85)
function Ring([double]$cx, [double]$cy, [double]$rx, [double]$ry, [double]$start, $keys) { $m = [ordered]@{}; $n = $keys.Count
  for ($i = 0; $i -lt $n; $i++) { $a = ($start + 360 * $i / $n) * [math]::PI / 180; $m[$keys[$i]] = @(($cx + $rx * [math]::Cos($a)), ($cy + $ry * [math]::Sin($a))) }; $m }
function Arc($keys) { $m = [ordered]@{}; $n = $keys.Count
  for ($i = 0; $i -lt $n; $i++) { $a = [math]::PI * (1 - $i / ($n - 1)); $m[$keys[$i]] = @((0.5 + 0.4 * [math]::Cos($a)), (0.74 - 0.52 * [math]::Sin($a))) }; $m }
# Nodes: SSDs, then hard drives, then the Backblaze cloud when it is installed. Presets are generated for any number of drives.
$script:HasCloud = $script:Primary -and $script:Primary -ne 'none' -and $script:CloudCatalog.Contains($script:Primary)
$script:Ssd = @($script:Letters | Where-Object { -not $script:DriveInfo[$_].isHdd }); $script:Hdd = @($script:Letters | Where-Object { $script:DriveInfo[$_].isHdd })
$script:NodeKeys = @($script:Ssd) + @($script:Hdd) + @($(if ($script:HasCloud) { 'CLOUD' }))
$script:Hub = if ($script:Hdd.Count) { $script:Hdd[0] } elseif ($script:Letters.Count) { $script:Letters[0] } else { 'CLOUD' }
function Spread($n, $i, [double]$lo, [double]$hi) { if ($n -le 1) { ($lo + $hi) / 2 } else { $lo + ($hi - $lo) * $i / ($n - 1) } }
function Build-Presets {
  $k = $script:NodeKeys; $n = $k.Count; $P = [ordered]@{}
  $g = [ordered]@{}; $cols = @(@($script:Ssd), @($script:Hdd)) | Where-Object { $_.Count }; $ci = 0; $x0 = 0.11
  foreach ($col in $cols) { for ($i = 0; $i -lt $col.Count; $i++) { $g[$col[$i]] = @(($x0 + $(if ($ci -eq 1 -and $col.Count -gt 1 -and $i % 2) { 0.23 } else { 0 })), (Spread $col.Count $i 0.26 0.74)) }; $ci++; $x0 = 0.37 }
  if ($script:HasCloud) { $g['CLOUD'] = @(0.86, 0.3) }; $P.Grid = $g
  $ring = @($(if ($script:HasCloud) { 'CLOUD' })) + @($script:Hdd) + @([array]::Reverse(($r = @($script:Ssd))) ; $r) | Where-Object { $_ }
  $P.Circle = Ring 0.5 0.47 0.36 0.33 -90 $ring
  $l = [ordered]@{}; for ($i = 0; $i -lt $n; $i++) { $l[$k[$i]] = @((Spread $n $i 0.1 0.9), 0.47) }; $P.Line = $l
  $st = [ordered]@{}; $st[$script:Hub] = @(0.5, 0.47); $others = @($k | Where-Object { $_ -ne $script:Hub })
  for ($i = 0; $i -lt $others.Count; $i++) { $a = (-135 + 360 * $i / [math]::Max(1, $others.Count)) * [math]::PI / 180; $st[$others[$i]] = @((0.5 + 0.37 * [math]::Cos($a)), (0.47 + 0.3 * [math]::Sin($a))) }; $P.Star = $st
  $t = [ordered]@{}; $rows = @(@(@($(if ($script:HasCloud) { 'CLOUD' })), 0.17), @(@($script:Hdd), 0.47), @(@($script:Ssd), 0.77))
  foreach ($row in $rows) { $items = @($row[0] | Where-Object { $_ }); for ($i = 0; $i -lt $items.Count; $i++) { $t[$items[$i]] = @((Spread $items.Count $i 0.2 0.8), $row[1]) } }; $P.Tiers = $t
  $z = [ordered]@{}; for ($i = 0; $i -lt $n; $i++) { $z[$k[$i]] = @((Spread $n $i 0.1 0.9), $(if ($i % 2) { 0.74 } else { 0.22 })) }; $P.Zigzag = $z
  $P.Arc = if ($n -ge 2) { Arc $k } else { $l }
  $P }
$script:Presets = Build-Presets
function Reset-FlowNodes {   # the online backup was switched: rebuild the node list and presets; nodes glide to their new places
  $script:HasCloud = $script:Primary -and $script:Primary -ne 'none' -and $script:CloudCatalog.Contains($script:Primary)
  $script:NodeKeys = @($script:Ssd) + @($script:Hdd) + @($(if ($script:HasCloud) { 'CLOUD' })); $script:Presets = Build-Presets
  $tgt = $script:Presets[$script:Preset]; foreach ($k in @($script:NodePos.Keys)) { if (-not $tgt.Contains($k)) { $script:NodePos.Remove($k); $script:NodeRects.Remove($k) } }
  foreach ($k in $tgt.Keys) { if (-not $script:NodePos.Contains($k)) { $script:NodePos[$k] = @($tgt[$k][0], $tgt[$k][1]) } }
  if ($script:PinNode -and -not $script:NodePos.Contains($script:PinNode)) { $script:PinNode = $null }; $flow.Invalidate(); foreach ($b in $script:PresetButtons) { $b.Invalidate() } }
$script:PresetTips = @{ Grid = 'SSDs, then hard drives, then the cloud'; Circle = 'Everything around a ring'; Line = 'One row, fastest to slowest storage'
  Star = 'The main hard drive in the middle'; Tiers = 'Cloud on top, hard drives, then SSDs'; Zigzag = 'Alternating up and down'; Arc = 'A rainbow arc, left to right' }
$script:PresetFile = Join-Path $script:AppHome 'flowpreset.txt'
$script:Preset = 'Grid'; if (Test-Path $script:PresetFile) { $t = (Get-Content $script:PresetFile -Raw).Trim(); if ($script:Presets.Contains($t)) { $script:Preset = $t } }
$script:NodePos = [ordered]@{}; foreach ($k in $script:Presets[$script:Preset].Keys) { $script:NodePos[$k] = @($script:Presets[$script:Preset][$k]) }# Largest node scale at which no two nodes overlap and every node stays inside the map
function Fit-Scale($W, $H) { $bw = 162; $bh = 128; $sc = 1.3; $keys = @($script:NodePos.Keys)
  for ($i = 0; $i -lt $keys.Count; $i++) { $a = $script:NodePos[$keys[$i]]
    $sc = [math]::Min($sc, [math]::Min(($a[0] * $W - 6) * 2 / $bw, ((1 - $a[0]) * $W - 6) * 2 / $bw)); $sc = [math]::Min($sc, [math]::Min(($a[1] * $H - 6) * 2 / $bh, ((0.9 - $a[1]) * $H) * 2 / $bh))
    for ($j = $i + 1; $j -lt $keys.Count; $j++) { $b = $script:NodePos[$keys[$j]]
      $sc = [math]::Min($sc, [math]::Max([math]::Abs($a[0] - $b[0]) * $W / $bw, [math]::Abs($a[1] - $b[1]) * $H / $bh)) } }
  [math]::Max(0.45, $sc) }
function Set-Preset([string]$name) { $script:Preset = $name; try { Set-Content $script:PresetFile $name -Encoding UTF8 } catch {}; foreach ($b in $script:PresetButtons) { $b.Invalidate() } }
function Round-Rect([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
  $p = New-Object Drawing.Drawing2D.GraphicsPath; $d = 2 * $r
  $p.AddArc($x, $y, $d, $d, 180, 90); $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90); $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90); $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90); $p.CloseFigure(); $p }
function Bez([Drawing.PointF]$a, [Drawing.PointF]$c1, [Drawing.PointF]$c2, [Drawing.PointF]$b, [double]$t) { $u = 1 - $t
  New-Object Drawing.PointF(($u*$u*$u*$a.X + 3*$u*$u*$t*$c1.X + 3*$u*$t*$t*$c2.X + $t*$t*$t*$b.X), ($u*$u*$u*$a.Y + 3*$u*$u*$t*$c1.Y + 3*$u*$t*$t*$c2.Y + $t*$t*$t*$b.Y)) }
function Node-Center($k, $W, $H) { $p = $script:NodePos[$k]; New-Object Drawing.PointF(($p[0] * $W), ($p[1] * $H)) }
# Cloud silhouette: left puff, big top puff, right puff and a rounded base; $pad grows it (for the red outline)
function Cloud-Region([float]$cx, [float]$cy, [float]$cw, [float]$ch, [float]$pad) {
  $r = $null
  foreach ($e in @(@(0.0, 0.40, 0.40, 0.55), @(0.20, 0.0, 0.54, 0.86), @(0.58, 0.28, 0.42, 0.64))) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath; $p.AddEllipse(($cx + $cw * $e[0] - $pad), ($cy + $ch * $e[1] - $pad), ($cw * $e[2] + 2 * $pad), ($ch * $e[3] + 2 * $pad))
    if ($r) { $r.Union($p) } else { $r = New-Object Drawing.Region($p) }; $p.Dispose() }
  $base = Round-Rect ($cx + $cw * 0.1 - $pad) ($cy + $ch * 0.55 - $pad) ($cw * 0.82 + 2 * $pad) ($ch * 0.40 + 2 * $pad) ($ch * 0.18 + $pad); $r.Union($base); $base.Dispose(); $r }
$script:BzLogo = $null; $lp = Join-Path $env:ProgramFiles 'Backblaze\bzlogo.ico'   # read from the user's own Backblaze install; never shipped
if (Test-Path $lp) { try { $ic = New-Object Drawing.Icon($lp, 128, 128); $script:BzLogo = $ic.ToBitmap(); $ic.Dispose() } catch {} }
function Get-Flows {
  $now = Get-Date; $list = @()
  foreach ($k in @($script:Flows.Keys)) { $f = $script:Flows[$k]; if (($now - $f.t).TotalSeconds -gt 6) { $script:Flows.Remove($k) } else { $list += $f } }
  # File History: its catalog was written in the last 10 minutes and its backup drive is busy writing
  $fh = $script:Fh
  if ($fh -and $fh.enabled -and $fh.targetLetter -and $fh.lastActivity -and ((Get-Date) - $fh.lastActivity).TotalMinutes -lt 10 -and $script:DStat[$fh.targetLetter] -and $script:DStat[$fh.targetLetter].wr -gt 1MB) {
    $src = @($fh.sourceLetters | Where-Object { $_ -ne $fh.targetLetter -and $script:NodePos.Contains($_) } | Sort-Object { if ($script:DStat[$_]) { -$script:DStat[$_].rd } else { 0 } }) | Select-Object -First 1
    if ($src -and $script:NodePos.Contains($fh.targetLetter)) { $list += @{ from = $src; to = $fh.targetLetter; label = 'File History  {0}/s' -f (Fmt-Bytes $script:DStat[$fh.targetLetter].wr); color = [Drawing.Color]::FromArgb(200, 160, 255); speed = 0.35 } } }
  # cloud drive (OneDrive, Dropbox, ...): its synced folder changed in the last 6 seconds and its app is running
  $pid1 = $script:Primary; if ($pid1 -and $pid1 -ne 'backblaze' -and $script:NodePos.Contains('CLOUD') -and $script:CloudStats[$pid1] -and $script:CloudStats[$pid1].last -and ((Get-Date) - $script:CloudStats[$pid1].last).TotalSeconds -lt 6) {
    $cf = Get-CloudFolder $pid1; $cl = if ($cf -match '^([A-Za-z]):') { $Matches[1].ToUpper() }; $cc = $script:CloudCatalog[$pid1].color
    if ($cl -and $script:NodePos.Contains($cl) -and (Test-CloudRunning $pid1)) { $list += @{ from = $cl; to = 'CLOUD'; label = "$($script:CloudCatalog[$pid1].name) syncing"; color = [Drawing.Color]::FromArgb($cc[0], $cc[1], $cc[2]); speed = 0.4 } } }
  # Backblaze: from the drive its current file is on
  if ($script:Bz -and $script:Bz.state -eq 'transmitting' -and $script:Bz.drive -and $script:NodePos.Contains($script:Bz.drive) -and $script:NodePos.Contains('CLOUD') -and $script:Primary -eq 'backblaze') { $list += @{ from = $script:Bz.drive; to = 'CLOUD'; label = 'Backblaze  {0:N0} Mbit/s' -f ($script:NetUp * 8 / 1e6); color = [Drawing.Color]::FromArgb(255, 170, 70); speed = [math]::Min(0.9, 0.2 + $script:NetUp * 8 / 1e6 / 150) } }
  $list }
# ---------- drive info card: hover a drive (or the cloud) for details; click to pin it ----------
$script:NodeRects = @{}; $script:HoverNode = $null; $script:PinNode = $null
function Get-ReliabilityFor($letter) {
  # temperature, wear and errors from Windows' storage reliability counters (often needs admin; cached either way)
  $di = $script:DriveInfo[$letter]; if (-not $di -or $di.disk -lt 0) { return $null }
  if ($script:Reliability.ContainsKey($di.disk)) { return $script:Reliability[$di.disk] }
  $r = $null; try { $pd = Get-PhysicalDisk | Where-Object { [int]$_.DeviceId -eq $di.disk } | Select-Object -First 1; if ($pd) { $c = $pd | Get-StorageReliabilityCounter -ErrorAction Stop
      $r = @{ temp = $c.Temperature; tempMax = $c.TemperatureMax; wear = $c.Wear; hours = $c.PowerOnHours; readErr = $c.ReadErrorsUncorrected; writeErr = $c.WriteErrorsUncorrected } } } catch {}
  $script:Reliability[$di.disk] = $r; $r }
function Get-CardInfo($k) {
  $rows = New-Object Collections.Generic.List[object]; $warn = [Drawing.Color]::FromArgb(255, 150, 110); $good = [Drawing.Color]::FromArgb(120, 210, 140)
  function Row($a, $b, $c) { $rows.Add(@($a, $b, $c)) }
  if ($k -eq 'CLOUD' -and $script:Primary -ne 'backblaze') { $cs = Get-CloudStatus $script:Primary
    Row 'Status' $cs.state $(if ($cs.state -match 'not') { $warn } else { $good })
    Row 'App' $(if ($cs.installed) { 'installed' + $(if ($cs.running) { ', running' } else { ', not running' }) } else { 'not found on this PC' }) $null
    if ($cs.kind -eq 'sync') { Row 'Synced folder' $(if ($cs.folder) { $cs.folder } else { 'not found - choose it in the taskbar menu' }) $(if ($cs.folder) { $null } else { $warn }) }
    if ($cs.folder -and (Test-Path -LiteralPath $cs.folder)) { $dl = if ($cs.folder -match '^([A-Za-z]):') { $Matches[1].ToUpper() }; if ($dl -and $script:DFree[$dl]) { Row 'On drive' ('{0}:  {1} free' -f $dl, (Fmt-Bytes $script:DFree[$dl].free)) $null } }
    if ($cs.stats) { Row 'Changes seen' $(if ($cs.stats.changes) { '{0:N0} since opened, last {1}' -f $cs.stats.changes, (Fmt-Ago $cs.stats.last) } else { 'none since opened' }) $null
      if ($cs.stats.lastFile) { Row 'Last file' ([IO.Path]::GetFileName($cs.stats.lastFile)) $null } }
    Row 'Account' $(if ($cs.linkedOn) { "linked $($cs.linkedOn) (signed in on its own site)" } else { 'not linked here - taskbar menu > Link account' }) $null
    $others = @($script:Cloud.Keys | Where-Object { $_ -ne $script:Primary -and $script:Cloud[$_].monitor } | ForEach-Object { $o = Get-CloudStatus $_; "$($o.name): $($o.state)" })
    if ($others.Count) { Row 'Also monitored' ($others -join '; ') $null }
    return @{ title = $cs.name; sub = $(if ($cs.kind -eq 'sync') { 'Cloud drive (keeps a folder in sync)' } else { 'Online backup service' }); rows = $rows; bar = $null } }
  if ($k -eq 'CLOUD') { $b = $script:Bz
    $title = 'Backblaze'; $sub = 'Offsite cloud backup'
    if (-not $b) { Row 'Status' 'No data yet' $null; return @{ title = $title; sub = $sub; rows = $rows; bar = $null } }
    Row 'State' $(if ($b.state -eq 'transmitting') { 'Uploading' } else { [string]$b.state }) $(if ($b.state -eq 'transmitting') { $good } else { $null })
    Row 'Selected' (Fmt-Bytes $b.total) $null
    Row 'Uploaded' ('{0:N1}%' -f $b.pct) $null
    Row 'Left' ('{0} in {1:N0} files' -f (Fmt-Bytes $b.left), $b.leftFiles) $null
    if ($b.rate -gt 0) { Row 'Speed' ('{0}/s  ({1:N0} Mbit/s)' -f (Fmt-Bytes $b.rate), ($b.rate * 8 / 1e6)) $null; Row 'Done in' ('about ' + (Fmt-Span ($b.left / $b.rate))) $null }
    Row 'Today' ('{0:N0} files uploaded{1}' -f $b.okToday, $(if ($b.failToday) { ", $($b.failToday) failed (retried)" } else { '' })) $null
    if ($b.current) { Row 'Now' ([IO.Path]::GetFileName($b.current)) $null }
    Row 'Left per drive' ($b.perDrive -join '  ') $null
    return @{ title = $title; sub = $sub; rows = $rows; bar = $b.pct / 100; barText = 'uploaded' } }
  $di = $script:DriveInfo[$k]; $fr = $script:DFree[$k]; $st = $script:DStat[$k]
  $size = if ($fr) { [double]$fr.size } else { $di.size }; $free = if ($fr) { [double]$fr.free } else { $di.free }; $used = $size - $free
  $title = '{0}:  {1}' -f $k, $(if ($di.label) { $di.label } else { 'Local disk' }); $sub = (@($di.model, $di.kind, $di.fs) | Where-Object { $_ }) -join '  |  '
  Row 'Capacity' ('{0}  -  {1} used, {2} free' -f (Fmt-Bytes $size), (Fmt-Bytes $used), (Fmt-Bytes $free)) $(if ($free / [math]::Max(1.0, [double]$size) -lt 0.05) { $warn } else { $null })
  Row 'Health' $(if ($di.health) { $di.health } else { 'unknown' }) $(if ($di.health -eq 'Healthy') { $good } elseif ($di.health) { $warn } else { $null })
  $rel = Get-ReliabilityFor $k
  if ($rel) { $bits = @(); if ($rel.temp) { $bits += "$($rel.temp) C" + $(if ($rel.tempMax) { " (max $($rel.tempMax) C)" } else { '' }) }; if ($rel.wear -ne $null) { $bits += "wear $($rel.wear)%" }; if ($rel.hours) { $bits += '{0:N0} h powered on' -f $rel.hours }
    if ($bits.Count) { Row 'Sensors' ($bits -join ', ') $null }; if ($rel.readErr -or $rel.writeErr) { Row 'Errors' ('{0} read, {1} write (uncorrected)' -f [int]$rel.readErr, [int]$rel.writeErr) $warn } }
  else { Row 'Sensors' 'run as administrator for temperature and wear' $dim }
  if ($st) { Row 'Now' ('read {0}/s, write {1}/s, busy {2:N0}%' -f (Fmt-Bytes $st.rd), (Fmt-Bytes $st.wr), $st.busy) $null }
  if ($script:Peak[$k]) { Row 'Peak' ('read {0}/s, write {1}/s' -f (Fmt-Bytes $script:Peak[$k].rd), (Fmt-Bytes $script:Peak[$k].wr)) $null
    Row 'Since opened' ('{0} read, {1} written ({2})' -f (Fmt-Bytes $script:Moved[$k].rd), (Fmt-Bytes $script:Moved[$k].wr), (Fmt-Span ((Get-Date) - $script:OpenedAt).TotalSeconds)) $null }
  $roles = @(); $fh = $script:Fh
  if ($fh -and $fh.configured) { if ($fh.targetLetter -eq $k) { $roles += 'File History backup drive' } elseif ($fh.sourceLetters -contains $k) { $roles += ('File History protects {0} folder(s) here' -f @($fh.folders | Where-Object { $_ -like "${k}:*" }).Count) } }
  if ($script:Bz) { $pd = $script:Bz.perDrive | Where-Object { $_ -like "${k}:*" } | Select-Object -First 1; if ($pd) { $roles += ('Backblaze: ' + $pd.Substring(3) + ' left to upload') } }
  Row 'Backups' $(if ($roles.Count) { $roles -join '; ' } else { 'not covered by File History or Backblaze' }) $(if ($roles.Count) { $null } else { $warn })
  @{ title = $title; sub = $sub; rows = $rows; bar = $used / [math]::Max(1.0, [double]$size); barText = 'used'; hist = $script:Hist["${k}:"] } }
function Draw-DriveCard($g, $W, $H) {
  $k = if ($script:PinNode) { $script:PinNode } else { $script:HoverNode }; if (-not $k -or -not $script:NodeRects[$k]) { return }
  $info = Get-CardInfo $k; $nr = $script:NodeRects[$k]
  $rgb = if ($k -eq 'CLOUD') { @(226, 30, 42) } elseif ($script:DriveInfo[$k].isHdd) { @(70, 120, 200) } else { @(60, 180, 160) }; $base = [Drawing.Color]::FromArgb($rgb[0], $rgb[1], $rgb[2])
  $fT = New-Object Drawing.Font('Segoe UI Semibold', 11); $fS = New-Object Drawing.Font('Segoe UI', 8.5); $fR = New-Object Drawing.Font('Segoe UI', 9)
  $cw = 360; $lw = 96; $lh = 19; $ch = 58 + $info.rows.Count * $lh + $(if ($info.bar -ne $null) { 26 } else { 0 }) + $(if ($info.hist) { 46 } else { 0 })
  # beside the node, kept inside the map
  $x = $nr.Right + 12; if ($x + $cw -gt $W - 4) { $x = $nr.Left - 12 - $cw }; if ($x -lt 4) { $x = [math]::Max(4, $W - $cw - 4) }
  $y = [math]::Max(4, [math]::Min($nr.Top, $H - $ch - 4))
  $sh = Round-Rect ($x + 4) ($y + 6) $cw $ch 12; $sb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(110, 0, 0, 0)); $g.FillPath($sb, $sh); $sb.Dispose(); $sh.Dispose()
  $p = Round-Rect $x $y $cw $ch 12
  $lg = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.RectangleF($x, $y, $cw, $ch)), [Drawing.Color]::FromArgb(250, 56, 60, 70), [Drawing.Color]::FromArgb(250, 34, 36, 42), 90); $g.FillPath($lg, $p); $lg.Dispose()
  $g.SetClip($p); $tb = New-Object Drawing.SolidBrush($base); $g.FillRectangle($tb, $x, $y, $cw, 4); $tb.Dispose(); $g.ResetClip()
  $bp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(200, $base), 1.5); $g.DrawPath($bp, $p); $bp.Dispose(); $p.Dispose()
  $wB = New-Object Drawing.SolidBrush($fg); $dB = New-Object Drawing.SolidBrush($dim)
  $g.DrawString($info.title, $fT, $wB, $x + 12, $y + 9); $g.DrawString($info.sub, $fS, $dB, $x + 13, $y + 31)
  $pinTxt = if ($script:PinNode) { 'pinned - click to close' } else { 'click to pin' }; $ps = $g.MeasureString($pinTxt, $fS); $g.DrawString($pinTxt, $fS, $dB, $x + $cw - $ps.Width - 10, $y + 12)
  $yy = $y + 52
  if ($info.bar -ne $null) { $bw = $cw - 24; $tr = Round-Rect ($x + 12) $yy $bw 9 4; $tk = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(24, 25, 28)); $g.FillPath($tk, $tr); $tk.Dispose(); $tr.Dispose()
    $fc = if ($info.barText -eq 'used' -and $info.bar -gt 0.9) { [Drawing.Color]::FromArgb(255, 110, 110) } elseif ($info.barText -eq 'used' -and $info.bar -gt 0.75) { [Drawing.Color]::FromArgb(255, 180, 90) } else { $base }
    if ($info.bar -gt 0.01) { $fp = Round-Rect ($x + 12) $yy ([math]::Max(8, $bw * [math]::Min(1, $info.bar))) 9 4; $fb = New-Object Drawing.SolidBrush($fc); $g.FillPath($fb, $fp); $fb.Dispose(); $fp.Dispose() }
    $g.DrawString(('{0:N1}% {1}' -f (100 * $info.bar), $info.barText), $fS, $dB, $x + 12, $yy + 10); $yy += 26 }
  foreach ($r in $info.rows) { $g.DrawString($r[0], $fR, $dB, $x + 12, $yy)
    $vb = New-Object Drawing.SolidBrush($(if ($r[2]) { $r[2] } else { $fg })); $sf = New-Object Drawing.StringFormat; $sf.Trimming = 'EllipsisCharacter'; $sf.FormatFlags = 'NoWrap'
    $g.DrawString([string]$r[1], $fR, $vb, (New-Object Drawing.RectangleF(($x + 12 + $lw), $yy, ($cw - $lw - 24), $lh)), $sf); $vb.Dispose(); $sf.Dispose(); $yy += $lh }
  if ($info.hist -and $info.hist.Count -gt 1) { $gx = $x + 12; $gw = $cw - 24; $gh = 34; $gy = $yy + 6
    $gp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(70, 72, 78)); $g.DrawRectangle($gp, $gx, $gy, $gw, $gh); $gp.Dispose()
    $pts = New-Object 'Collections.Generic.List[Drawing.PointF]'; $h = $info.hist; $start = 180 - $h.Count
    for ($i = 0; $i -lt $h.Count; $i++) { $pts.Add((New-Object Drawing.PointF(($gx + ($start + $i) * $gw / 179), ($gy + $gh - $h[$i] / 100 * ($gh - 2))))) }
    $lp = New-Object Drawing.Pen($base, 1.5); $g.DrawLines($lp, $pts.ToArray()); $lp.Dispose(); $g.DrawString('busy %, last 3 min', $fS, $dB, $gx + 3, $gy + 1) }
  $wB.Dispose(); $dB.Dispose(); $fT.Dispose(); $fS.Dispose(); $fR.Dispose() }
function Hit-Node($pt) { foreach ($k in @($script:NodeRects.Keys)) { if ($script:NodePos.Contains($k) -and $script:NodeRects[$k].Contains([float]$pt.X, [float]$pt.Y)) { return $k } }; $null }
$flow.Add_MouseMove({ param($s, $e) $h = Hit-Node $e.Location; if ($h -ne $script:HoverNode) { $script:HoverNode = $h; $flow.Cursor = $(if ($h) { [Windows.Forms.Cursors]::Hand } else { [Windows.Forms.Cursors]::Default }); $flow.Invalidate() } })
$flow.Add_MouseLeave({ $script:HoverNode = $null; $flow.Invalidate() })
$flow.Add_MouseClick({ param($s, $e) if ($e.Button -ne 'Left') { return }; $h = Hit-Node $e.Location; $script:PinNode = $(if ($h -and $h -ne $script:PinNode) { $h } else { $null }); $flow.Invalidate() })

$flow.Add_Paint({ param($s, $e)
  $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'ClearTypeGridFit'
  $W = [float]$s.ClientSize.Width; $H = [float]$s.ClientSize.Height; if ($W -lt 200 -or $H -lt 150) { return }
  $sc = Fit-Scale $W $H; $nw = 150 * $sc; $nh = 118 * $sc
  $white = New-Object Drawing.SolidBrush($fg); $dimB = New-Object Drawing.SolidBrush($dim)
  $fSmall = New-Object Drawing.Font('Segoe UI', [float](8.5 * $sc)); $fBig = New-Object Drawing.Font('Segoe UI Semibold', [float](13 * $sc)); $fLab = New-Object Drawing.Font('Segoe UI Semibold', [float](9 * $sc))
  # ---- arrows (behind nodes) ----
  $script:Riders = @()
  $flows = @(Get-Flows); $seen = @{}
  foreach ($f in $flows) {
    $a = Node-Center $f.from $W $H; $b = Node-Center $f.to $W $H; $key = "$($f.from)>$($f.to)"; if ($seen[$key]) { continue }; $seen[$key] = 1
    $dx = $b.X - $a.X; $dy = $b.Y - $a.Y; $len = [math]::Sqrt($dx * $dx + $dy * $dy); if ($len -lt 1) { continue }
    $nx = -$dy / $len; $ny = $dx / $len; $bend = 0.18 * $len
    # arc wider around any node sitting on the straight path (e.g. Line: D: to the cloud passes F:)
    foreach ($ok in $script:NodePos.Keys) { if ($ok -eq $f.from -or $ok -eq $f.to) { continue }; $oc = Node-Center $ok $W $H
      for ($tt = 0.25; $tt -le 0.75; $tt += 0.25) { if ([math]::Abs($a.X + $dx * $tt - $oc.X) -lt $nw * 0.6 -and [math]::Abs($a.Y + $dy * $tt - $oc.Y) -lt $nh * 0.6) { $bend = [math]::Max($bend, 0.42 * $len) } } }
    if ($bend -gt 0.2 * $len -and $ny -gt 0) { $nx = -$nx; $ny = -$ny }
    # start/end at the node edges
    $ux = $dx / $len; $uy = $dy / $len; $ea = [math]::Min($nw, $nh) * 0.62
    $p0 = New-Object Drawing.PointF(($a.X + $ux * $ea), ($a.Y + $uy * $ea)); $p3 = New-Object Drawing.PointF(($b.X - $ux * $ea), ($b.Y - $uy * $ea))
    $c1 = New-Object Drawing.PointF(($p0.X + $dx * 0.3 + $nx * $bend), ($p0.Y + $dy * 0.3 + $ny * $bend)); $c2 = New-Object Drawing.PointF(($p3.X - $dx * 0.3 + $nx * $bend), ($p3.Y - $dy * 0.3 + $ny * $bend))
    $col = $f.color
    $glow = New-Object Drawing.Pen([Drawing.Color]::FromArgb(40, $col), [float](10 * $sc)); $g.DrawBezier($glow, $p0, $c1, $c2, $p3); $glow.Dispose()
    $line = New-Object Drawing.Pen([Drawing.Color]::FromArgb(150, $col), [float](2 * $sc)); $line.DashStyle = 'Dash'; $line.DashOffset = [float](-$script:Phase * 30 * $(if ($f.speed) { $f.speed * 2 } else { 1 })); $g.DrawBezier($line, $p0, $c1, $c2, $p3); $line.Dispose()
    # moving packets
    $spd = if ($f.speed) { $f.speed } else { 0.5 }; $n = 5
    for ($i = 0; $i -lt $n; $i++) { $t = (($script:Phase * $spd) + $i / $n) % 1.0; $pt = Bez $p0 $c1 $c2 $p3 $t; $r = 4.5 * $sc
      $gb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(60, $col)); $g.FillEllipse($gb, $pt.X - 2 * $r, $pt.Y - 2 * $r, 4 * $r, 4 * $r); $gb.Dispose()
      $cb = New-Object Drawing.SolidBrush($col); $g.FillEllipse($cb, $pt.X - $r, $pt.Y - $r, 2 * $r, 2 * $r); $cb.Dispose() }
    $script:Riders += @{ p0 = $p0; c1 = $c1; c2 = $c2; p3 = $p3; spd = $spd; n = $n; seed = $script:Riders.Count / ($n * $spd) }
    # arrowhead
    $q = Bez $p0 $c1 $c2 $p3 0.97; $hx = $p3.X - $q.X; $hy = $p3.Y - $q.Y; $hl = [math]::Sqrt($hx * $hx + $hy * $hy); if ($hl -gt 0) { $hx /= $hl; $hy /= $hl }
    $s1 = 11 * $sc; $tri = @((New-Object Drawing.PointF($p3.X, $p3.Y)), (New-Object Drawing.PointF(($p3.X - $hx * $s1 - $hy * $s1 * 0.6), ($p3.Y - $hy * $s1 + $hx * $s1 * 0.6))), (New-Object Drawing.PointF(($p3.X - $hx * $s1 + $hy * $s1 * 0.6), ($p3.Y - $hy * $s1 - $hx * $s1 * 0.6))))
    $ab = New-Object Drawing.SolidBrush($col); $g.FillPolygon($ab, $tri); $ab.Dispose()
    # label at the curve's middle
    $m = Bez $p0 $c1 $c2 $p3 0.5; $txt = $f.label; $sz = $g.MeasureString($txt, $fSmall); if ($len -lt 170) { $off = $sz.Width / 2 + 16 * $sc; $m = New-Object Drawing.PointF(($m.X + [math]::Abs($nx) * $off), ($m.Y + [math]::Abs($ny) * $off)) }
    $lp = Round-Rect ($m.X - $sz.Width / 2 - 6) ($m.Y - $sz.Height / 2 - 2) ($sz.Width + 12) ($sz.Height + 4) (8 * $sc)
    $lb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(220, 24, 25, 28)); $g.FillPath($lb, $lp); $lb.Dispose()
    $lpen = New-Object Drawing.Pen([Drawing.Color]::FromArgb(160, $col), 1); $g.DrawPath($lpen, $lp); $lpen.Dispose(); $lp.Dispose()
    $tb2 = New-Object Drawing.SolidBrush($col); $g.DrawString($txt, $fSmall, $tb2, $m.X - $sz.Width / 2, $m.Y - $sz.Height / 2); $tb2.Dispose() }
  # ---- drive nodes ----
  foreach ($k in @($script:NodePos.Keys | Where-Object { $_ -ne 'CLOUD' })) {
    $c = Node-Center $k $W $H; $x = $c.X - $nw / 2; $y = $c.Y - $nh / 2; $script:NodeRects[$k] = New-Object Drawing.RectangleF($x, $y, $nw, $nh); $st = $script:DStat[$k]; $fr = $script:DFree[$k]
    $busy = if ($st) { $st.busy } else { 0 }; $di = $script:DriveInfo[$k]; $kind = if ($di) { $di.kind } else { '' }
    $isHdd = [bool]($di -and $di.isHdd); $base = if ($isHdd) { [Drawing.Color]::FromArgb(70, 120, 200) } else { [Drawing.Color]::FromArgb(60, 180, 160) }
    # glow when busy
    if ($busy -gt 5) { $ga = [int][math]::Min(120, $busy * 1.2 * (0.75 + 0.25 * [math]::Sin($script:Phase * 6))); $gp = Round-Rect ($x - 6) ($y - 6) ($nw + 12) ($nh + 12) (16 * $sc)
      $gbr = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb($ga, $base)); $g.FillPath($gbr, $gp); $gbr.Dispose(); $gp.Dispose() }
    $card = Round-Rect $x $y $nw $nh (12 * $sc)
    $lg = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.RectangleF($x, $y, $nw, $nh)), [Drawing.Color]::FromArgb(64, 68, 78), [Drawing.Color]::FromArgb(38, 40, 46), 90); $g.FillPath($lg, $card); $lg.Dispose()
    $bp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(140, $base), [float](1.5 * $sc)); $g.DrawPath($bp, $card); $bp.Dispose(); $card.Dispose()
    # icon: HDD = platter, SSD/NVMe = chip
    $ix = $x + 12 * $sc; $iy = $y + 12 * $sc; $is = 34 * $sc
    if ($isHdd) { $pb = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.RectangleF($ix, $iy, $is, $is)), [Drawing.Color]::FromArgb(200, 205, 215), [Drawing.Color]::FromArgb(110, 115, 125), 45)
      $g.FillEllipse($pb, $ix, $iy, $is, $is); $pb.Dispose(); $hub = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(60, 62, 70)); $g.FillEllipse($hub, $ix + $is * 0.38, $iy + $is * 0.38, $is * 0.24, $is * 0.24); $hub.Dispose()
      $ang = $script:Phase * (1 + $busy / 10); $arm = New-Object Drawing.Pen([Drawing.Color]::FromArgb(230, $base), [float](2.2 * $sc)); $cx = $ix + $is / 2; $cy = $iy + $is / 2
      $g.DrawLine($arm, $cx, $cy, [float]($cx + [math]::Cos($ang) * $is * 0.45), [float]($cy + [math]::Sin($ang) * $is * 0.45)); $arm.Dispose() }
    else { $chip = Round-Rect ($ix + $is * 0.12) ($iy + $is * 0.12) ($is * 0.76) ($is * 0.76) (4 * $sc); $cb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(25, 27, 32)); $g.FillPath($cb, $chip); $cb.Dispose()
      $cp = New-Object Drawing.Pen($base, [float](1.5 * $sc)); $g.DrawPath($cp, $chip); $chip.Dispose()
      for ($i = 0; $i -lt 4; $i++) { $o = $is * (0.22 + 0.19 * $i); $g.DrawLine($cp, $ix + $o, $iy, $ix + $o, $iy + $is * 0.12); $g.DrawLine($cp, $ix + $o, $iy + $is * 0.88, $ix + $o, $iy + $is); $g.DrawLine($cp, $ix, $iy + $o, $ix + $is * 0.12, $iy + $o); $g.DrawLine($cp, $ix + $is * 0.88, $iy + $o, $ix + $is, $iy + $o) }
      $cp.Dispose() }
    # activity LED
    $led = if ($busy -gt 5) { [Drawing.Color]::FromArgb(255, [int](120 + $busy), 90) } else { [Drawing.Color]::FromArgb(70, 75, 80) }; $lbr = New-Object Drawing.SolidBrush($led); $g.FillEllipse($lbr, $x + $nw - 18 * $sc, $y + 10 * $sc, 8 * $sc, 8 * $sc); $lbr.Dispose()
    # deleting pulse
    if ($script:DelPulse[$k] -and ((Get-Date) - $script:DelPulse[$k]).TotalSeconds -lt 4) { $dp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(200, 255, 110, 110), [float](2 * $sc)); $rr = 6 * $sc + ($script:Phase * 40 % 30) * $sc
      $g.DrawEllipse($dp, $c.X - $nw / 2 - $rr / 2, $c.Y - $nh / 2 - $rr / 2, $rr, $rr); $dp.Dispose(); $g.DrawString('deleting', $fSmall, (New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 140, 140))), $x + $nw - 62 * $sc, $y + $nh - 18 * $sc) }
    # text
    $g.DrawString("${k}:", $fBig, $white, $ix + $is + 8 * $sc, $iy - 2 * $sc)
    $g.DrawString($kind, $fSmall, $dimB, $ix + $is + 8 * $sc, $iy + 20 * $sc)
    if ($fr) { $by = $y + 56 * $sc; $bw = $nw - 24 * $sc; $used = 1 - $fr.free / $fr.size
      $tr = Round-Rect ($x + 12 * $sc) $by $bw (7 * $sc) (3 * $sc); $tbr = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(25, 27, 32)); $g.FillPath($tbr, $tr); $tbr.Dispose(); $tr.Dispose()
      $fillc = if ($used -gt 0.9) { [Drawing.Color]::FromArgb(255, 110, 110) } elseif ($used -gt 0.75) { [Drawing.Color]::FromArgb(255, 180, 90) } else { $base }
      if ($used -gt 0.02) { $fp = Round-Rect ($x + 12 * $sc) $by ([math]::Max(6, $bw * $used)) (7 * $sc) (3 * $sc); $fb = New-Object Drawing.SolidBrush($fillc); $g.FillPath($fb, $fp); $fb.Dispose(); $fp.Dispose() }
      $g.DrawString(('{0} free' -f (Fmt-Bytes $fr.free)), $fSmall, $dimB, $x + 10 * $sc, $by + 9 * $sc) }
    if ($st) { $g.DrawString(('R {0}/s  W {1}/s' -f (Fmt-Bytes $st.rd), (Fmt-Bytes $st.wr)), $fSmall, $white, $x + 10 * $sc, $y + $nh - 22 * $sc) } }
  # ---- Backblaze node: white cloud with a red outline and Backblaze's flame (from its installed bzlogo.ico) ----
  if ($script:NodePos.Contains('CLOUD')) {
  $c = Node-Center 'CLOUD' $W $H; $cw = 160 * $sc; $ch = 100 * $sc; $cx = $c.X - $cw / 2; $cy = $c.Y - $ch / 2 - 10 * $sc; $script:NodeRects['CLOUD'] = New-Object Drawing.RectangleF($cx, $cy, $cw, $ch)
  $isBz = ($script:Primary -eq 'backblaze'); $cc = $script:CloudCatalog[$script:Primary].color; $bzRed = [Drawing.Color]::FromArgb($cc[0], $cc[1], $cc[2]); $cst = Get-CloudStatus $script:Primary
  $active = $(if ($isBz) { $script:Bz -and $script:Bz.state -eq 'transmitting' } else { $cst.state -eq 'syncing' })
  if ($active) { $glowA = [int](45 + 35 * [math]::Sin($script:Phase * 5)); $gpth = New-Object Drawing.Drawing2D.GraphicsPath; $gpth.AddEllipse($cx - 24 * $sc, $cy - 20 * $sc, $cw + 48 * $sc, $ch + 40 * $sc)
    $pgb = New-Object Drawing.Drawing2D.PathGradientBrush($gpth); $pgb.CenterColor = [Drawing.Color]::FromArgb($glowA, $bzRed); $pgb.SurroundColors = @([Drawing.Color]::FromArgb(0, $bzRed)); $g.FillPath($pgb, $gpth); $pgb.Dispose(); $gpth.Dispose() }
  $outer = Cloud-Region $cx $cy $cw $ch (2.8 * $sc); $rb = New-Object Drawing.SolidBrush($bzRed); $g.FillRegion($rb, $outer); $rb.Dispose(); $outer.Dispose()
  $inner = Cloud-Region $cx $cy $cw $ch 0
  $wb = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.RectangleF($cx, $cy, $cw, $ch)), [Drawing.Color]::White, [Drawing.Color]::FromArgb(232, 234, 240), 90); $g.FillRegion($wb, $inner); $wb.Dispose(); $inner.Dispose()
  if ($isBz -and $script:BzLogo) { $ls = $ch * 0.56; $g.InterpolationMode = 'HighQualityBicubic'; $g.DrawImage($script:BzLogo, [float]($cx + $cw * 0.49 - $ls / 2), [float]($cy + $ch * 0.52 - $ls / 2), [float]$ls, [float]$ls) }
  if (-not $isBz) { $ini = New-Object Drawing.Font('Segoe UI Semibold', [float](22 * $sc)); $ib2 = New-Object Drawing.SolidBrush($bzRed); $is2 = $g.MeasureString($cst.name.Substring(0, 1), $ini); $g.DrawString($cst.name.Substring(0, 1), $ini, $ib2, $cx + $cw * 0.49 - $is2.Width / 2, $cy + $ch * 0.55 - $is2.Height / 2); $ib2.Dispose(); $ini.Dispose() }
  $t1 = if (-not $isBz) { $cst.name } elseif ($script:Bz) { 'Backblaze  {0:N1}%' -f $script:Bz.pct } else { 'Backblaze' }; $s1z = $g.MeasureString($t1, $fLab); $g.DrawString($t1, $fLab, $white, $c.X - $s1z.Width / 2, $cy + $ch + 6 * $sc)
  if (-not $isBz) { $t3 = $cst.state; $s3z = $g.MeasureString($t3, $fSmall); $g.DrawString($t3, $fSmall, $dimB, $c.X - $s3z.Width / 2, $cy + $ch + 6 * $sc + $s1z.Height) }
  elseif ($script:Bz) { $t3 = '{0} left' -f (Fmt-Bytes $script:Bz.left); $s3z = $g.MeasureString($t3, $fSmall); $g.DrawString($t3, $fSmall, $dimB, $c.X - $s3z.Width / 2, $cy + $ch + 6 * $sc + $s1z.Height) } }
  # ---- prospectors: one rides each active flow, hopping from ball to ball ----
  if ($script:ShowProspector) { foreach ($rd in $script:Riders) { Draw-Rider $g $rd $sc } }
  # legend
  $ly = $H - 18; $lx = 8.0
  foreach ($it in @(@('moving', [Drawing.Color]::FromArgb(90, 170, 255)), @('copying', [Drawing.Color]::FromArgb(120, 210, 140)), @('File History', [Drawing.Color]::FromArgb(200, 160, 255)), @('Backblaze upload', [Drawing.Color]::FromArgb(255, 170, 70)))) {
    $lb3 = New-Object Drawing.SolidBrush($it[1]); $g.FillEllipse($lb3, $lx, $ly + 4, 8, 8); $lb3.Dispose(); $g.DrawString($it[0], $font, $dimB, $lx + 11, $ly); $lx += $g.MeasureString($it[0], $font).Width + 26 }
  Draw-DriveCard $g $W $H
  $white.Dispose(); $dimB.Dispose(); $fSmall.Dispose(); $fBig.Dispose(); $fLab.Dispose() })
$flow.Add_Resize({ $flow.Invalidate() })
# preset buttons below the map: each shows a mini picture of its arrangement
$flowHost = New-Object Windows.Forms.Panel; $flowHost.BackColor = $flow.BackColor
$presetBar = New-Object Windows.Forms.FlowLayoutPanel; $presetBar.Dock = 'Bottom'; $presetBar.Height = 54; $presetBar.BackColor = [Drawing.Color]::FromArgb(36, 38, 44); $presetBar.Padding = '4,4,4,0'; $presetBar.WrapContents = $false; $presetBar.AutoScroll = $true
$presetTip = New-Object Windows.Forms.ToolTip
$script:PresetButtons = @()
$script:MiniColors = @{ CLOUD = [Drawing.Color]::FromArgb(226, 30, 42) }; foreach ($l in $script:Letters) { $script:MiniColors[$l] = $(if ($script:DriveInfo[$l].isHdd) { [Drawing.Color]::FromArgb(70, 120, 200) } else { [Drawing.Color]::FromArgb(60, 180, 160) }) }
foreach ($name in $script:Presets.Keys) {
  $pb = New-Object Windows.Forms.Label; $pb.Size = New-Object Drawing.Size(74, 46); $pb.Margin = '2,0,2,0'; $pb.Tag = $name; $pb.Cursor = [Windows.Forms.Cursors]::Hand; Set-DoubleBuffered $pb
  $presetTip.SetToolTip($pb, "$name - $($script:PresetTips[$name])")
  $pb.Add_MouseEnter({ param($s) $script:HotPreset = $s.Tag; $s.Invalidate() }); $pb.Add_MouseLeave({ param($s) $script:HotPreset = $null; $s.Invalidate() })
  $pb.Add_Click({ param($s) Set-Preset $s.Tag })
  $pb.Add_Paint({ param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'; $name = $s.Tag; $sel = ($name -eq $script:Preset); $hot = ($name -eq $script:HotPreset)
    $r = Round-Rect 1 1 ($s.Width - 3) ($s.Height - 3) 7
    $bgc = if ($sel) { [Drawing.Color]::FromArgb(40, 70, 115) } elseif ($hot) { [Drawing.Color]::FromArgb(56, 60, 68) } else { [Drawing.Color]::FromArgb(44, 46, 52) }
    $bb = New-Object Drawing.SolidBrush($bgc); $g.FillPath($bb, $r); $bb.Dispose()
    $pen = New-Object Drawing.Pen($(if ($sel) { $accent } else { [Drawing.Color]::FromArgb(70, 72, 78) }), $(if ($sel) { 1.6 } else { 1 })); $g.DrawPath($pen, $r); $pen.Dispose(); $r.Dispose()
    # mini map: the two backup paths, then the five nodes
    $p = $script:Presets[$name]; $mx = 10; $my = 4; $mw = $s.Width - 20; $mh = 22
    $pt = { param($k) New-Object Drawing.PointF(($mx + $p[$k][0] * $mw), ($my + $p[$k][1] / 0.9 * $mh)) }
    $mh2 = @($p.Keys | Where-Object { $_ -ne $script:Hub -and $_ -ne 'CLOUD' }) | Select-Object -First 1   # preview: the hub's two typical backup paths
    if ($p.Contains('CLOUD') -and $p.Contains($script:Hub)) { $lp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(150, 255, 170, 70), 1.2); $g.DrawLine($lp, (& $pt $script:Hub), (& $pt 'CLOUD')); $lp.Dispose() }
    if ($mh2 -and $p.Contains($script:Hub)) { $lp = New-Object Drawing.Pen([Drawing.Color]::FromArgb(150, 200, 160, 255), 1.2); $g.DrawLine($lp, (& $pt $script:Hub), (& $pt $mh2)); $lp.Dispose() }
    foreach ($k in $p.Keys) { $c = & $pt $k; $rad = if ($k -eq 'CLOUD') { 3.6 } else { 2.8 }; $nb = New-Object Drawing.SolidBrush($script:MiniColors[$k]); $g.FillEllipse($nb, $c.X - $rad, $c.Y - $rad, 2 * $rad, 2 * $rad); $nb.Dispose() }
    $tb = New-Object Drawing.SolidBrush($(if ($sel) { $fg } else { $dim })); $sf = New-Object Drawing.StringFormat; $sf.Alignment = 'Center'
    $g.DrawString($name, $font, $tb, (New-Object Drawing.RectangleF(0, 27, $s.Width, 18)), $sf); $tb.Dispose(); $sf.Dispose() })
  $presetBar.Controls.Add($pb); $script:PresetButtons += $pb }
$flowHost.Controls.Add($presetBar); $flow.Dock = 'Fill'; $flowHost.Controls.Add($flow); $flow.BringToFront()
[void](New-Widget 'flow' 'Flow map' $flowHost)
$anim = New-Object Windows.Forms.Timer; $anim.Interval = 50
$anim.Add_Tick({ $script:Phase += 0.05
  # glide nodes toward the chosen preset (eases out over about half a second)
  $tgt = $script:Presets[$script:Preset]; foreach ($k in $tgt.Keys) { $c = $script:NodePos[$k]; $t = $tgt[$k]
    $c[0] += ($t[0] - $c[0]) * 0.2; $c[1] += ($t[1] - $c[1]) * 0.2; if ([math]::Abs($t[0] - $c[0]) -lt 0.0005) { $c[0] = $t[0] }; if ([math]::Abs($t[1] - $c[1]) -lt 0.0005) { $c[1] = $t[1] } }
  if ($flow.Visible) { $flow.Invalidate() } })

# ---------- tools: background scans with a results window ----------
# Each scan runs in its own runspace so the window stays live; it reports through <AppHome>\jobs\<tool>-progress.txt
# (the same job protocol scripts use, so Current job shows it). Nothing is ever deleted by a scan: the results window
# can send checked items to the Recycle Bin after a confirmation, and Windows warns before anything too big for the
# Recycle Bin would be deleted permanently.
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class BPShell {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct SHFILEOPSTRUCT { public IntPtr hwnd; public uint wFunc; public string pFrom; public string pTo; public ushort fFlags;
    [MarshalAs(UnmanagedType.Bool)] public bool fAnyOperationsAborted; public IntPtr hNameMappings; public string lpszProgressTitle; }
  [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SHFileOperation(ref SHFILEOPSTRUCT op);
  // FO_DELETE with FOF_ALLOWUNDO (Recycle Bin), FOF_NOCONFIRMATION (we already asked) and FOF_WANTNUKEWARNING
  // (Windows asks again before anything would be deleted permanently because it does not fit in the Recycle Bin)
  public static int Recycle(IntPtr owner, string[] paths) {
    var op = new SHFILEOPSTRUCT(); op.hwnd = owner; op.wFunc = 3; op.pFrom = string.Join("\0", paths) + "\0\0"; op.fFlags = 0x40 | 0x10 | 0x4000;
    int r = SHFileOperation(ref op); return op.fAnyOperationsAborted ? -1 : r; } }
'@
# Photos: a 64-bit difference hash per picture (similar pictures differ in few bits) and preview thumbnails. Decoding goes
# through Windows' imaging codecs at reduced size (JPEG decodes at 1/8 scale), so it is fast and reads HEIC when Windows'
# HEIF extension is installed. EXIF orientation is applied, so a rotated copy still matches.
$script:ImgReady = $false
try { Add-Type -AssemblyName PresentationCore, WindowsBase, System.Xaml
  Add-Type -ReferencedAssemblies @([Windows.Media.Imaging.BitmapImage].Assembly.Location, [Windows.Threading.Dispatcher].Assembly.Location, [System.Xaml.XamlType].Assembly.Location, 'System.Drawing') -TypeDefinition @'
using System; using System.IO; using System.Threading.Tasks; using System.Windows.Media; using System.Windows.Media.Imaging;
public static class BPImg {
  static int Orient(BitmapFrame fr) { try { var md = fr.Metadata as BitmapMetadata; if (md != null) { object o = md.GetQuery("System.Photo.Orientation"); if (o != null) { int v = Convert.ToInt32(o); if (v >= 1 && v <= 8) return v; } } } catch {} return 1; }
  static BitmapFrame Frame(byte[] bytes) { return BitmapDecoder.Create(new MemoryStream(bytes), BitmapCreateOptions.DelayCreation | BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.None).Frames[0]; }
  static BitmapSource Decode(byte[] bytes, int pw, int ph) { var bi = new BitmapImage(); bi.BeginInit(); bi.CacheOption = BitmapCacheOption.OnLoad; bi.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
    bi.StreamSource = new MemoryStream(bytes); if (pw > 0) bi.DecodePixelWidth = pw; if (ph > 0) bi.DecodePixelHeight = ph; bi.EndInit(); bi.Freeze(); return bi; }
  public static int Bits(long v) { ulong x = (ulong)v; x = x - ((x >> 1) & 0x5555555555555555UL); x = (x & 0x3333333333333333UL) + ((x >> 2) & 0x3333333333333333UL); x = (x + (x >> 4)) & 0x0F0F0F0F0F0F0F0FUL; return (int)((x * 0x0101010101010101UL) >> 56); }
  public static long DHash(string path, out int w, out int h) {
    byte[] bytes = File.ReadAllBytes(path); var fr = Frame(bytes); w = fr.PixelWidth; h = fr.PixelHeight; int o = Orient(fr); if (o >= 5) { int t = w; w = h; h = t; }
    var gray = new FormatConvertedBitmap(Decode(bytes, 32, 32), PixelFormats.Gray8, null, 0); int gw = gray.PixelWidth, gh = gray.PixelHeight;
    int stride = (gw + 3) & ~3; var px = new byte[stride * gh]; gray.CopyPixels(px, stride, 0);
    var s = new int[32, 32]; for (int y = 0; y < 32; y++) for (int x = 0; x < 32; x++) s[x, y] = px[(y * gh / 32) * stride + x * gw / 32];
    var d = new int[32, 32];   // as displayed: EXIF orientation applied
    for (int y = 0; y < 32; y++) for (int x = 0; x < 32; x++) { int v;
      switch (o) { case 2: v = s[31 - x, y]; break; case 3: v = s[31 - x, 31 - y]; break; case 4: v = s[x, 31 - y]; break; case 5: v = s[y, x]; break;
        case 6: v = s[y, 31 - x]; break; case 7: v = s[31 - y, 31 - x]; break; case 8: v = s[31 - y, x]; break; default: v = s[x, y]; break; } d[x, y] = v; }
    var c = new int[9, 8];
    for (int cy = 0; cy < 8; cy++) for (int cx = 0; cx < 9; cx++) { int x0 = cx * 32 / 9, x1 = (cx + 1) * 32 / 9, sum = 0, n = 0; for (int y = cy * 4; y < cy * 4 + 4; y++) for (int x = x0; x < x1; x++) { sum += d[x, y]; n++; } c[cx, cy] = n > 0 ? sum / n : 0; }
    long hash = 0; int bit = 0; for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) { if (c[x, y] > c[x + 1, y]) hash |= 1L << bit; bit++; }
    return hash; }
  // hashes many files in parallel; w[i] = -1 when a file cannot be decoded
  public static void HashMany(string[] paths, long[] hash, int[] w, int[] h, int threads) {
    Parallel.For(0, paths.Length, new ParallelOptions { MaxDegreeOfParallelism = threads }, i => { try { int a, b; hash[i] = DHash(paths[i], out a, out b); w[i] = a; h[i] = b; } catch { w[i] = -1; } }); }
  static int Find(int[] p, int x) { while (p[x] != x) { p[x] = p[p[x]]; x = p[x]; } return x; }
  // groups pictures whose hashes differ in at most maxDist of 64 bits; returns a group id per picture (-1 = skipped)
  public static int[] Group(long[] hash, bool[] ok, int maxDist) {
    int n = hash.Length; var p = new int[n]; for (int i = 0; i < n; i++) p[i] = i;
    for (int i = 0; i < n; i++) { if (!ok[i]) continue; long a = hash[i];
      for (int j = i + 1; j < n; j++) { if (ok[j] && Bits(a ^ hash[j]) <= maxDist) { int ri = Find(p, i), rj = Find(p, j); if (ri != rj) p[rj] = ri; } } }
    var r = new int[n]; for (int i = 0; i < n; i++) r[i] = ok[i] ? Find(p, i) : -1; return r; }
  public static System.Drawing.Bitmap Thumb(string path, int max) {
    byte[] bytes = File.ReadAllBytes(path); var fr = Frame(bytes); int o = Orient(fr);
    BitmapSource b = fr.PixelWidth >= fr.PixelHeight ? Decode(bytes, Math.Min(max, fr.PixelWidth), 0) : Decode(bytes, 0, Math.Min(max, fr.PixelHeight));
    var enc = new BmpBitmapEncoder(); enc.Frames.Add(BitmapFrame.Create(b)); var ms = new MemoryStream(); enc.Save(ms); ms.Position = 0;
    System.Drawing.Bitmap copy; using (var tmp = new System.Drawing.Bitmap(ms)) { copy = new System.Drawing.Bitmap(tmp); }
    System.Drawing.RotateFlipType rf = System.Drawing.RotateFlipType.RotateNoneFlipNone;
    switch (o) { case 2: rf = System.Drawing.RotateFlipType.RotateNoneFlipX; break; case 3: rf = System.Drawing.RotateFlipType.Rotate180FlipNone; break; case 4: rf = System.Drawing.RotateFlipType.RotateNoneFlipY; break;
      case 5: rf = System.Drawing.RotateFlipType.Rotate90FlipX; break; case 6: rf = System.Drawing.RotateFlipType.Rotate90FlipNone; break; case 7: rf = System.Drawing.RotateFlipType.Rotate270FlipX; break; case 8: rf = System.Drawing.RotateFlipType.Rotate270FlipNone; break; }
    copy.RotateFlip(rf); return copy; }
}
'@; $script:ImgReady = $true } catch { }
$script:ToolCommon = @'
param($prog)
$script:sw = [Diagnostics.Stopwatch]::StartNew()
function P([string]$text, [switch]$Now) { if ($Now -or $script:sw.ElapsedMilliseconds -gt 700) { $script:sw.Restart(); try { [IO.File]::WriteAllText($prog, $text) } catch {} } }
function Walk([string]$root, [switch]$Dirs) {   # every file (or folder) under root; skips folders it cannot read and junctions
  $st = New-Object Collections.Generic.Stack[string]; $st.Push($root)
  while ($st.Count) { $di = New-Object IO.DirectoryInfo($st.Pop())
    try { foreach ($s in $di.EnumerateDirectories()) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $st.Push($s.FullName); if ($Dirs) { $s } } } } catch {}
    if (-not $Dirs) { try { foreach ($f in $di.EnumerateFiles()) { $f } } catch {} } } }
function Row($cells, $path, [double]$size, [bool]$check, [bool]$canCheck, $group) { @{ cells = $cells; path = $path; size = $size; check = $check; canCheck = $canCheck; group = $group } }
function FmtB([double]$b) { if ($b -ge 1TB) { '{0:N2} TB' -f ($b / 1TB) } elseif ($b -ge 1GB) { '{0:N1} GB' -f ($b / 1GB) } elseif ($b -ge 1MB) { '{0:N1} MB' -f ($b / 1MB) } elseif ($b -ge 1KB) { '{0:N0} KB' -f ($b / 1KB) } else { "$b B" } }
'@
$script:ToolScripts = @{
  dupes = @'
param($prog, $roots, [long]$minSize)
$bySize = @{}; $n = 0
foreach ($r in $roots) { foreach ($f in (Walk $r)) { $n++; if ($f.Length -ge $minSize) { $l = $f.Length; $lst = $bySize[$l]; if (-not $lst) { $lst = New-Object Collections.Generic.List[object]; $bySize[$l] = $lst }; $lst.Add($f) }
    P ("0/1 looking at files: {0:N0}" -f $n) } }
$cands = @($bySize.Values | Where-Object { $_.Count -gt 1 }); $total = 0; foreach ($c in $cands) { $total += $c.Count }; $done = 0
$sha = [Security.Cryptography.SHA256]::Create(); $buf = New-Object byte[] 65536
function HashPart($p) { try { $fs = [IO.File]::OpenRead($p); try { $k = $fs.Read($buf, 0, $buf.Length); [BitConverter]::ToString($sha.ComputeHash($buf, 0, $k)) } finally { $fs.Dispose() } } catch { $null } }
function HashAll($p) { try { $fs = [IO.File]::OpenRead($p); try { [BitConverter]::ToString($sha.ComputeHash($fs)) } finally { $fs.Dispose() } } catch { $null } }
$groups = New-Object Collections.Generic.List[object]
foreach ($c in $cands) { $part = @{}
  foreach ($f in $c) { $done++; P ("{0}/{1} comparing files with the same size" -f $done, $total); $h = HashPart $f.FullName; if ($h) { if (-not $part[$h]) { $part[$h] = New-Object Collections.Generic.List[object] }; $part[$h].Add($f) } }
  foreach ($pl in $part.Values) { if ($pl.Count -lt 2) { continue }
    $full = @{}; if ($pl[0].Length -le 65536) { $full['x'] = $pl } else { foreach ($f in $pl) { $h = HashAll $f.FullName; if ($h) { if (-not $full[$h]) { $full[$h] = New-Object Collections.Generic.List[object] }; $full[$h].Add($f) } } }
    foreach ($g in $full.Values) { if ($g.Count -ge 2) { $groups.Add(@($g | Sort-Object LastWriteTime)) } } } }
$rows = New-Object Collections.Generic.List[object]; $gi = 0; $waste = 0.0; $extra = 0
foreach ($g in ($groups | Sort-Object { - $_[0].Length * ($_.Count - 1) })) { $gi++
  for ($i = 0; $i -lt $g.Count; $i++) { $f = $g[$i]; if ($i) { $waste += $f.Length; $extra++ }
    $rows.Add((Row @($gi, $(if ($i) { 'copy' } else { 'keep (oldest)' }), $f.FullName, (FmtB $f.Length), $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm')) $f.FullName $f.Length ([bool]$i) $true $gi)) } }
P ("DONE {0:N0} duplicate groups, {1:N0} extra copies ({2})" -f $gi, $extra, (FmtB $waste)) -Now
@{ title = 'Duplicate files'; columns = @(@('Group', 60), @('Role', 100), @('Path', 520), @('Size', 90), @('Modified', 130)); rows = $rows; recycle = $true; dupes = $true
   summary = ("{0:N0} files looked at. {1:N0} groups of identical files (same size and SHA-256), {2:N0} extra copies using {3}. The oldest file in each group is unchecked and kept." -f $n, $gi, $extra, (FmtB $waste)) }
'@
  hogs = @'
param($prog, $roots)
$top = New-Object Collections.Generic.List[object]; $dirSize = @{}; $n = 0; $sum = 0.0
foreach ($r in $roots) { $rl = $r.TrimEnd('\').Length
  foreach ($f in (Walk $r)) { $n++; $sum += $f.Length; $top.Add($f); if ($top.Count -gt 4000) { $keep = @($top | Sort-Object Length -Descending | Select-Object -First 300); $top.Clear(); foreach ($k in $keep) { $top.Add($k) } }
    $rest = $f.DirectoryName.Substring([math]::Min($rl, $f.DirectoryName.Length)).TrimStart('\'); $first = if ($rest) { Join-Path $r.TrimEnd('\') ($rest.Split('\')[0]) } else { $r }; $dirSize[$first] = [double]$dirSize[$first] + $f.Length
    P ("0/1 measuring: {0:N0} files, {1}" -f $n, (FmtB $sum)) } }
$rows = New-Object Collections.Generic.List[object]
foreach ($d in ($dirSize.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 40)) { $rows.Add((Row @('Folder', $d.Key, (FmtB $d.Value), ('{0:N1}%' -f (100 * $d.Value / [math]::Max(1.0, $sum))), '') $d.Key $d.Value $false $false 0)) }
foreach ($f in ($top | Sort-Object Length -Descending | Select-Object -First 300)) { $rows.Add((Row @('File', $f.FullName, (FmtB $f.Length), ('{0:N1}%' -f (100 * $f.Length / [math]::Max(1.0, $sum))), $f.LastWriteTime.ToString('yyyy-MM-dd')) $f.FullName $f.Length $false $true 0)) }
P ("DONE {0:N0} files, {1}" -f $n, (FmtB $sum)) -Now
@{ title = 'Space hogs'; columns = @(@('Type', 60), @('Path', 560), @('Size', 90), @('Share', 70), @('Modified', 100)); rows = $rows; recycle = $true
   summary = ("{0:N0} files, {1} in all. Biggest folders first, then the 300 biggest files. Nothing is checked: tick files to send them to the Recycle Bin." -f $n, (FmtB $sum)) }
'@
  empty = @'
param($prog, $roots)
$rows = New-Object Collections.Generic.List[object]; $all = 0
foreach ($r in $roots) { $dirs = New-Object Collections.Generic.List[string]; $dirs.Add($r.TrimEnd('\') + '\'); foreach ($d in (Walk $r -Dirs)) { $dirs.Add($d.FullName); $all++; P ("0/1 listing folders: {0:N0}" -f $all) }
  $empty = @{}; $byDepth = $dirs | Sort-Object { - ($_.Split('\').Count) }
  foreach ($d in $byDepth) { $ok = $true
    try { foreach ($e in [IO.Directory]::EnumerateFileSystemEntries($d)) { if (-not $empty.ContainsKey($e)) { $ok = $false; break } } } catch { $ok = $false }
    if ($ok) { $empty[$d.TrimEnd('\')] = $true } }
  foreach ($d in $empty.Keys) { $parent = Split-Path $d -Parent; if ($d -ne $r.TrimEnd('\') -and -not $empty.ContainsKey($parent)) { $rows.Add((Row @($d, (Get-Item -LiteralPath $d -Force).LastWriteTime.ToString('yyyy-MM-dd')) $d 0 $true $true 0)) } } }
P ("DONE {0:N0} empty folders" -f $rows.Count) -Now
@{ title = 'Empty folders'; columns = @(@('Folder', 700), @('Modified', 110)); rows = @($rows | Sort-Object { $_.path }); recycle = $true
   summary = ("{0:N0} folders looked at; {1:N0} hold no files at all (folders that only hold empty folders count as one)." -f $all, $rows.Count) }
'@
  compare = @'
param($prog, $roots)
$src = $roots[0].TrimEnd('\'); $dst = $roots[1].TrimEnd('\'); $a = @{}; $n = 0
foreach ($f in (Walk $src)) { $n++; $a[$f.FullName.Substring($src.Length)] = $f; P ("0/1 reading the original: {0:N0} files" -f $n) }
$rows = New-Object Collections.Generic.List[object]; $seen = @{}; $match = 0; $miss = 0; $diff = 0; $newer = 0; $extra = 0; $m = 0
foreach ($f in (Walk $dst)) { $m++; $rel = $f.FullName.Substring($dst.Length); $o = $a[$rel]; P ("{0}/{1} checking the backup" -f [math]::Min($m, $n), $n)
  if (-not $o) { $extra++; $rows.Add((Row @('Only in backup', $rel, '', (FmtB $f.Length)) $f.FullName $f.Length $false $true 0)); continue }
  $seen[$rel] = $true
  if ($o.Length -ne $f.Length) { $diff++; $rows.Add((Row @('Different size', $rel, (FmtB $o.Length), (FmtB $f.Length)) $o.FullName $o.Length $false $false 0)) }
  elseif (($o.LastWriteTimeUtc - $f.LastWriteTimeUtc).TotalSeconds -gt 2) { $newer++; $rows.Add((Row @('Changed since backup', $rel, (FmtB $o.Length), (FmtB $f.Length)) $o.FullName $o.Length $false $false 0)) }
  else { $match++ } }
foreach ($k in $a.Keys) { if (-not $seen[$k]) { $miss++; $rows.Add((Row @('Missing from backup', $k, (FmtB $a[$k].Length), '') $a[$k].FullName $a[$k].Length $false $false 0)) } }
P ("DONE {0:N0} match, {1:N0} missing, {2:N0} different" -f $match, $miss, ($diff + $newer)) -Now
@{ title = 'Compare folders'; columns = @(@('Result', 150), @('File (relative)', 520), @('Original', 90), @('Backup', 90)); rows = @($rows | Sort-Object { $_.cells[0] }); recycle = $true
   summary = ("Original: {0}  Backup: {1}`r`n{2:N0} files match (same size and time), {3:N0} missing from the backup, {4:N0} different size, {5:N0} changed since the backup, {6:N0} only in the backup." -f $src, $dst, $match, $miss, $diff, $newer, $extra) }
'@
  similar = @'
param($prog, $roots, [int]$maxDist)
$ext = @{ '.jpg' = 1; '.jpeg' = 1; '.jfif' = 1; '.png' = 1; '.bmp' = 1; '.gif' = 1; '.tif' = 1; '.tiff' = 1; '.heic' = 1; '.heif' = 1; '.webp' = 1 }
$list = New-Object Collections.Generic.List[object]; $n = 0
foreach ($r in $roots) { foreach ($f in (Walk $r)) { $n++; if ($f.Length -ge 20KB -and $ext.ContainsKey($f.Extension.ToLower())) { $list.Add($f) }; P ("0/1 looking for photos: {0:N0} files, {1:N0} photos" -f $n, $list.Count) } }
$cnt = $list.Count; $hash = New-Object long[] $cnt; $w = New-Object int[] $cnt; $h = New-Object int[] $cnt; $threads = [int][math]::Max(2, [Environment]::ProcessorCount / 2)
for ($i = 0; $i -lt $cnt; $i += 128) { $k = [math]::Min(128, $cnt - $i); $paths = [string[]]@(for ($j = 0; $j -lt $k; $j++) { $list[$i + $j].FullName })
  $hh = New-Object long[] $k; $ww = New-Object int[] $k; $he = New-Object int[] $k; [BPImg]::HashMany($paths, $hh, $ww, $he, $threads)
  [Array]::Copy($hh, 0, $hash, $i, $k); [Array]::Copy($ww, 0, $w, $i, $k); [Array]::Copy($he, 0, $h, $i, $k); P ("{0}/{1} reading photos" -f ($i + $k), $cnt) }
$ok = New-Object bool[] $cnt; $bad = 0; for ($i = 0; $i -lt $cnt; $i++) { $ok[$i] = ($w[$i] -gt 0 -and $hash[$i] -ne 0 -and $hash[$i] -ne -1); if ($w[$i] -le 0) { $bad++ } }
P ("{0}/{0} comparing photos" -f $cnt) -Now
$gid = [BPImg]::Group($hash, $ok, $maxDist); $groups = @{}
for ($i = 0; $i -lt $cnt; $i++) { if ($gid[$i] -ge 0) { $g = $groups[$gid[$i]]; if ($null -eq $g) { $g = New-Object Collections.Generic.List[int]; $groups[$gid[$i]] = $g }; $g.Add($i) } }
$sets = foreach ($g in $groups.Values) { if ($g.Count -lt 2) { continue }; $idx = @($g | Sort-Object { - ([double]$w[$_] * $h[$_]) }, { - $list[$_].Length }); $x = 0.0; foreach ($j in ($idx | Select-Object -Skip 1)) { $x += $list[$j].Length }; , @{ idx = $idx; extra = $x } }
$rows = New-Object Collections.Generic.List[object]; $gi = 0; $waste = 0.0; $extra = 0
foreach ($s in (@($sets) | Sort-Object { - $_.extra })) { $gi++; $keep = $s.idx[0]
  foreach ($j in $s.idx) { $f = $list[$j]; $d = [BPImg]::Bits($hash[$j] -bxor $hash[$keep]); if ($j -ne $keep) { $waste += $f.Length; $extra++ }
    $diff = if ($j -eq $keep) { '' } elseif ($d -eq 0 -and $f.Length -eq $list[$keep].Length) { 'identical' } elseif ($d -eq 0) { 'same picture' } else { "$d of 64 differ" }
    $rows.Add((Row @($gi, $(if ($j -eq $keep) { 'keep (largest)' } else { 'similar' }), $diff, $f.FullName, ('{0} x {1}' -f $w[$j], $h[$j]), (FmtB $f.Length), $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm')) $f.FullName $f.Length $false $true $gi)) } }
P ("DONE {0:N0} groups of similar photos, {1:N0} extra ({2})" -f $gi, $extra, (FmtB $waste)) -Now
@{ title = 'Similar photos'; columns = @(@('Group', 60), @('Role', 100), @('Difference', 110), @('Path', 430), @('Pixels', 100), @('Size', 80), @('Modified', 120)); rows = $rows; recycle = $true; dupes = $true; preview = $true
   summary = ("{0:N0} files looked at, {1:N0} photos compared{2}. {3:N0} groups of look-alike photos (resized, re-saved or rotated copies, and burst shots), {4:N0} extra photos using {5}. The largest photo in each group is marked keep. Nothing is checked: select a row to see it, then tick what to recycle." -f $n, ($cnt - $bad), $(if ($bad) { " ({0:N0} could not be read; HEIC photos need Windows' HEIF Image Extension)" -f $bad } else { '' }), $gi, $extra, (FmtB $waste)) }
'@
  fhcheck = @'
param($prog, $roots, $opt)
# File History keeps each copy as "<name> (yyyy_MM_dd HH_mm_ss UTC)<ext>" under Data\<drive letter>\<path>; long paths go to Data\$OF under numeric names
$data = $opt.data; $excl = @($opt.excl | Where-Object { $_ } | ForEach-Object { [IO.Path]::GetFullPath($_).TrimEnd('\') + '\' }); $want = [int]$opt.sample
$skip = 0x1000 -bor 0x40000 -bor 0x400000   # offline and cloud-placeholder files (not on this PC)
$rnd = New-Object Random; $pick = New-Object Collections.Generic.List[object]; $n = 0
foreach ($r in $roots) { if (-not (Test-Path -LiteralPath $r)) { continue }
  foreach ($f in (Walk $r)) { $p = $f.FullName; $x = $false; foreach ($e in $excl) { if ($p.StartsWith($e, [StringComparison]::OrdinalIgnoreCase)) { $x = $true; break } }
    if ($x -or ([int]$f.Attributes -band $skip)) { continue }
    $n++; if ($pick.Count -lt $want) { $pick.Add($f) } else { $j = $rnd.Next($n); if ($j -lt $want) { $pick[$j] = $f } }   # an even random sample of every protected file
    P ("0/1 listing protected files: {0:N0}" -f $n) } }
$re = New-Object Text.RegularExpressions.Regex(' \((\d{4})_(\d\d)_(\d\d) (\d\d)_(\d\d)_(\d\d) UTC\)'); $dirs = @{}
function Versions($dir) { if (-not $dirs.ContainsKey($dir)) { $m = @{}
    try { foreach ($v in [IO.Directory]::EnumerateFiles($dir)) { $nm = [IO.Path]::GetFileName($v); $mm = $re.Match($nm); if (-not $mm.Success) { continue }
        $g = $mm.Groups; $t = New-Object DateTime([int]$g[1].Value, [int]$g[2].Value, [int]$g[3].Value, [int]$g[4].Value, [int]$g[5].Value, [int]$g[6].Value, [DateTimeKind]::Utc)
        $orig = $nm.Remove($mm.Index, $mm.Length); if (-not $m[$orig] -or $m[$orig].t -lt $t) { $m[$orig] = @{ p = $v; t = $t; c = 1 + [int]$m[$orig].c } } elseif ($m[$orig]) { $m[$orig].c++ } } } catch {}
    $dirs[$dir] = $m }; $dirs[$dir] }
$sha = [Security.Cryptography.SHA256]::Create(); $buf = New-Object byte[] 16MB
function Get-Sig([string]$p, [long]$len) { $fs = [IO.File]::Open($p, 'Open', 'Read', 'ReadWrite, Delete')
  try { if ($len -le 1GB) { [BitConverter]::ToString($sha.ComputeHash($fs)) } else { $k = $fs.Read($buf, 0, $buf.Length); $a = [BitConverter]::ToString($sha.ComputeHash($buf, 0, $k)); $fs.Position = $len - $buf.Length; $k = $fs.Read($buf, 0, $buf.Length); $a + [BitConverter]::ToString($sha.ComputeHash($buf, 0, $k)) } } finally { $fs.Dispose() } }
$of = $null
$label = [ordered]@{ diff = 'DIFFERENT - copy does not match'; missing = 'MISSING from the backup'; unread = 'Could not read'; notyet = 'Not backed up yet'; changed = 'Changed since its last copy'; ok = 'OK - copy matches' }
$cnt = @{}; foreach ($k in $label.Keys) { $cnt[$k] = 0 }; $rows = New-Object Collections.Generic.List[object]; $i = 0
foreach ($f in $pick) { $i++; P ("{0}/{1} checking backup copies" -f $i, $pick.Count); $res = 'unread'; $copy = ''; $versions = 0
  try { $dn = $f.DirectoryName; $v = (Versions (Join-Path $data ($dn.Substring(0, 1) + $dn.Substring(2))))[$f.Name]
    if ($v) { $copy = $v.p; $versions = $v.c
      if ($f.LastWriteTimeUtc -gt $v.t.AddSeconds(2)) { $res = 'changed' }
      else { $bl = (New-Object IO.FileInfo($v.p)).Length; $res = $(if ($bl -ne $f.Length) { 'diff' } elseif ((Get-Sig $v.p $bl) -eq (Get-Sig $f.FullName $f.Length)) { 'ok' } else { 'diff' }) } }
    else { if ($null -eq $of) { $of = @{}; $od = Join-Path $data '$OF'; if (Test-Path -LiteralPath $od) { foreach ($c in (Walk $od)) { $l = $c.Length; if (-not $of[$l]) { $of[$l] = New-Object Collections.Generic.List[string] }; $of[$l].Add($c.FullName) } } }
      $mine = $null; foreach ($c in @($of[$f.Length])) { if (-not $c -or [IO.Path]::GetExtension($c) -ne $f.Extension) { continue }; if (-not $mine) { $mine = Get-Sig $f.FullName $f.Length }; if ((Get-Sig $c $f.Length) -eq $mine) { $copy = "$c (long-path folder)"; $versions = 1; $res = 'ok'; break } }
      if ($res -ne 'ok') { $res = $(if ($opt.since -and $f.LastWriteTime -gt $opt.since) { 'notyet' } else { 'missing' }) } } }
  catch { $res = 'unread'; $copy = $_.Exception.Message }
  $cnt[$res]++; $rows.Add((Row @($label[$res], $f.FullName, (FmtB $f.Length), $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm'), $(if ($versions) { $versions } else { '' }), $copy) $f.FullName $f.Length $false $false (@($label.Keys).IndexOf($res)))) }
P ("DONE {0:N0} checked: {1:N0} OK, {2:N0} missing, {3:N0} different" -f $pick.Count, $cnt.ok, $cnt.missing, $cnt.diff) -Now
$note = if ($opt.running) { ' File History is backing up right now, so files it has not reached yet show as missing: check again after it finishes.' } else { '' }
@{ title = 'Backup check'; columns = @(@('Result', 210), @('File', 470), @('Size', 80), @('Modified', 120), @('Copies', 60), @('Backup copy', 420)); rows = @($rows | Sort-Object { $_.group }, { $_.path }); recycle = $false
   summary = ("Checked {0:N0} files picked at random from {1:N0} files File History protects. {2:N0} match their newest backup copy exactly (SHA-256), {3:N0} changed after their last copy (an older copy exists), {4:N0} are newer than the last backup, {5:N0} are missing, {6:N0} do not match, {7:N0} could not be read. Run it again for another sample.{8}" -f $pick.Count, $n, $cnt.ok, $cnt.changed, $cnt.notyet, $cnt.missing, $cnt.diff, $cnt.unread, $note) }
'@
  map = @'
param($prog, $roots)
# folder tree with sizes; files of 50 MB or more get their own box, smaller ones are lumped per folder; tiny folders are not kept in detail
$script:n = 0; $script:sum = 0.0
function Scan([IO.DirectoryInfo]$d) {
  $node = @{ n = $d.Name; p = $d.FullName; s = 0.0; t = 'dir'; f = 0; k = New-Object Collections.Generic.List[object] }; $small = 0.0; $sc = 0
  try { foreach ($f in $d.EnumerateFiles()) { $script:n++; $script:sum += $f.Length; $node.f++
      if ($f.Length -ge 50MB) { $node.k.Add(@{ n = $f.Name; p = $f.FullName; s = [double]$f.Length; t = 'file'; k = $null }) } else { $small += $f.Length; $sc++ } } } catch {}
  P ("0/1 measuring: {0:N0} files, {1}" -f $script:n, (FmtB $script:sum))
  try { foreach ($s in $d.EnumerateDirectories()) { if ($s.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }; $c = Scan $s; if ($c.s -gt 0) { $node.k.Add($c) } } } catch {}
  if ($small -gt 0) { $node.k.Add(@{ n = $(if ($sc -eq 1) { '1 small file' } else { "$sc small files" }); p = $d.FullName; s = $small; t = 'files'; k = $null }) }
  foreach ($c in $node.k) { $node.s += $c.s }
  if ($node.s -lt 2MB) { $node.k = $null }
  $node }
$root = Scan (New-Object IO.DirectoryInfo($roots[0])); $root.n = $roots[0]
P ("DONE {0:N0} files, {1}" -f $script:n, (FmtB $script:sum)) -Now
@{ title = 'Space map'; map = $root; rows = @(); summary = ('{0:N0} files, {1}' -f $script:n, (FmtB $script:sum)) }
'@ }
$script:ToolRun = $null
function Pick-Folder([string]$why) { $d = New-Object Windows.Forms.FolderBrowserDialog; $d.Description = $why; $d.ShowNewFolderButton = $false; if ($d.ShowDialog($form) -eq 'OK') { $d.SelectedPath } }
function Start-Tool([string]$id, [string]$label, $roots, $extra) {
  if ($script:ToolRun) { Show-Info 'A tool is running' "$($script:ToolRun.label) is still running. Wait for it, or use Tools > Cancel the running tool."; return }
  $jobs = Join-Path $script:AppHome 'jobs'; $prog = Join-Path $jobs "$id-progress.txt"; Set-Content $prog "0/1 starting" -Encoding UTF8
  $body = $script:ToolScripts[$id]; $nl = $body.IndexOf("
"); $code = $body.Substring(0, $nl + 1) + $script:ToolCommon + "`r`n" + $body.Substring($nl + 1)   # param line first, then the shared helpers
  $ps = [PowerShell]::Create(); [void]$ps.AddScript($code)
  [void]$ps.AddArgument($prog); [void]$ps.AddArgument(@($roots)); if ($null -ne $extra) { [void]$ps.AddArgument($extra) }
  $script:ToolRun = @{ id = $id; label = $label; ps = $ps; handle = $ps.BeginInvoke(); started = Get-Date; prog = $prog }
  $status.Text = "$label running in the background - Current job shows its progress"; Write-Op 'scan' ($roots -join '; ') $label }
function Check-Tool { $t = $script:ToolRun; if (-not $t -or -not $t.handle.IsCompleted) { return }; $script:ToolRun = $null
  try { $out = $t.ps.EndInvoke($t.handle); $err = @($t.ps.Streams.Error) } catch { $out = $null; $err = @($_) } finally { $t.ps.Dispose() }
  $res = @($out | Where-Object { $_ -is [hashtable] -and $_.ContainsKey('rows') }) | Select-Object -Last 1
  if (-not $res) { $msg = if ($err.Count) { $err[0].ToString() } else { 'it was cancelled or returned nothing' }; Set-Content $t.prog "DONE stopped: $msg" -Encoding UTF8; $status.Text = "$($t.label) stopped: $msg"; return }
  $status.Text = '{0} finished in {1}' -f $t.label, (Fmt-Span ((Get-Date) - $t.started).TotalSeconds); if ($res.map) { Show-SpaceMap $res } else { Show-Results $res } }
function Start-Dupes([string]$r) { $mb = [Microsoft.VisualBasic.Interaction]::InputBox('Ignore files smaller than how many MB? (0 = check every file)', 'Find duplicate files', '1'); if ($mb -eq '') { return }
  Start-Tool 'dupes' 'Find duplicate files' @($r) ([long]([double]$mb * 1MB)) }
function Start-Similar([string]$r) { if (-not $script:ImgReady) { Show-Info 'Find similar photos' 'Windows'' imaging components could not be loaded, so photos cannot be compared on this PC.'; return }
  $lv = [Microsoft.VisualBasic.Interaction]::InputBox("How alike must photos be?`r`n`r`n1 = nearly identical (resized or re-saved copies)`r`n2 = similar (also small edits and crops) - recommended`r`n3 = loosely similar (also burst shots; check before recycling)", 'Find similar photos', '2'); if ($lv -eq '') { return }
  Start-Tool 'similar' 'Find similar photos' @($r) $(switch ($lv.Trim()) { '1' { 4 } '3' { 12 } default { 8 } }) }
function Start-SpaceMap([string]$r) { Start-Tool 'map' 'Space map' @($r) $null }
function Start-FhCheck([int]$sample = 0) { $fh = Get-FhInfo
  if (-not $fh.configured) { Show-Info 'Check File History backup' 'File History is not set up on this PC.'; return }
  if (-not $fh.targetPresent) { Show-Info 'Check File History backup' "File History's backup drive ($($fh.target)) is not connected."; return }
  if (-not $sample) { $k = [Microsoft.VisualBasic.Interaction]::InputBox("How many files should be checked? They are picked at random from everything File History protects, and each is compared with its newest backup copy byte for byte.", 'Check File History backup', '200'); if ($k -eq '') { return }; $sample = [math]::Max(1, [int]$k) }
  Start-Tool 'fhcheck' 'Backup check' @($fh.folders) @{ data = (Join-Path $fh.targetRoot 'Data'); excl = @($fh.excl); sample = $sample; since = $fh.lastActivity; running = [bool](Get-Process fhmanagew -ErrorAction SilentlyContinue) } }
function Get-DriveHealth {
  $rows = New-Object Collections.Generic.List[object]
  foreach ($pd in (Get-PhysicalDisk | Sort-Object { [int]$_.DeviceId })) { $c = $null; try { $c = $pd | Get-StorageReliabilityCounter -ErrorAction Stop } catch {}
    $letters = (@($script:Letters | Where-Object { $script:DriveInfo[$_].disk -eq [int]$pd.DeviceId }) | ForEach-Object { "${_}:" }) -join ' '
    $na = 'n/a (run as admin)'
    $rows.Add(@{ cells = @($letters, $pd.FriendlyName, "$($pd.MediaType) $($pd.BusType)", "$($pd.HealthStatus)", $(if ($c -and $c.Temperature) { "$($c.Temperature) C" } else { $na }), $(if ($c -and $null -ne $c.Wear) { "$($c.Wear)%" } else { $na }), $(if ($c -and $c.PowerOnHours) { '{0:N0}' -f $c.PowerOnHours } else { $na }), $(if ($c) { '{0} / {1}' -f [int]$c.ReadErrorsUncorrected, [int]$c.WriteErrorsUncorrected } else { $na }), (Fmt-Bytes $pd.Size))
      path = ''; size = 0; check = $false; canCheck = $false; group = 0 }) }
  $bad = @($rows | Where-Object { $_.cells[3] -ne 'Healthy' }).Count
  Show-Results @{ title = 'Drive health'; columns = @(@('Letters', 80), @('Model', 220), @('Type', 90), @('Health', 80), @('Temp', 110), @('Wear', 110), @('Hours on', 110), @('Errors r/w', 110), @('Size', 80)); rows = $rows; recycle = $false
    summary = $(if ($bad) { "$bad drive(s) are not reported Healthy - back them up and consider replacing them." } else { 'Windows reports every drive Healthy.' }) + ' Temperature, wear and error counts come from the drives'' own sensors; Windows only shares them with an administrator.' } }
function Show-Results($res) {
  $f = New-Object Windows.Forms.Form; $f.Text = "$($res.title) - $($script:AppName)"; $f.Size = New-Object Drawing.Size(1100, 680); $f.StartPosition = 'CenterParent'; $f.BackColor = $bg; $f.ForeColor = $fg; $f.Font = $font; if ($form.Icon) { $f.Icon = $form.Icon }
  $top = New-Object Windows.Forms.Label; $top.Dock = 'Top'; $top.Height = 54; $top.Padding = '10,8,10,0'; $top.Text = $res.summary; $top.UseMnemonic = $false
  $lv = New-Object Windows.Forms.ListView; $lv.Dock = 'Fill'; $lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.CheckBoxes = [bool]$res.recycle; $lv.BackColor = [Drawing.Color]::FromArgb(30, 32, 38); $lv.ForeColor = $fg; $lv.BorderStyle = 'None'; $lv.HideSelection = $false
  foreach ($c in $res.columns) { [void]$lv.Columns.Add($c[0], $c[1]) }
  $lv.BeginUpdate(); $shade = [Drawing.Color]::FromArgb(38, 40, 47)
  foreach ($r in $res.rows) { $it = New-Object Windows.Forms.ListViewItem([string]$r.cells[0]); foreach ($x in @($r.cells | Select-Object -Skip 1)) { [void]$it.SubItems.Add([string]$x) }
    $it.Tag = $r; $it.Checked = [bool]$r.check; if ($r.group -and $r.group % 2) { $it.BackColor = $shade }; if (-not $r.canCheck -and $res.recycle) { $it.ForeColor = $dim }; [void]$lv.Items.Add($it) }
  $lv.EndUpdate(); $lv.Add_ItemCheck({ param($s, $e) if (-not $s.Items[$e.Index].Tag.canCheck) { $e.NewValue = $e.CurrentValue } })
  $lv.Add_MouseUp({ param($s, $e) if ($e.Button -eq 'Right') { Show-ResultsMenu $s $e } })
  if ($res.preview) {   # photo preview of the selected row
    $pv = New-Object Windows.Forms.PictureBox; $pv.Dock = 'Right'; $pv.Width = 340; $pv.SizeMode = 'Zoom'; $pv.BackColor = [Drawing.Color]::FromArgb(24, 25, 28); $pv.Padding = '6,6,6,6'; $lv.Tag = $pv
    $lv.Add_SelectedIndexChanged({ param($s) $p = $s.Tag; if ($p.Image) { $p.Image.Dispose(); $p.Image = $null }
      if ($s.SelectedItems.Count -eq 1) { try { $p.Image = [BPImg]::Thumb($s.SelectedItems[0].Tag.path, 640) } catch {} } }) }
  try { [OmList]::Style($lv, (Wc 'jobs'), $hdrFont) } catch {}
  $bot = New-Object Windows.Forms.FlowLayoutPanel; $bot.Dock = 'Bottom'; $bot.Height = 46; $bot.Padding = '8,8,8,0'; $bot.BackColor = $panel
  $info = New-Object Windows.Forms.Label; $info.AutoSize = $true; $info.Margin = '12,8,0,0'; $info.ForeColor = $dim
  function Checked-Rows { @($lv.CheckedItems | ForEach-Object { $_.Tag } | Where-Object { $_.canCheck }) }
  $upd = { $c = @($lv.CheckedItems | ForEach-Object { $_.Tag }); $sz = 0.0; foreach ($x in $c) { $sz += $x.size }; $info.Text = $(if ($res.recycle) { '{0:N0} checked ({1})' -f $c.Count, (Fmt-Bytes $sz) } else { '{0:N0} rows' -f $lv.Items.Count }) }.GetNewClosure()
  $lv.Add_ItemChecked($upd)
  function Btn($text, $sb) { $b = New-Object Windows.Forms.Button; $b.Text = $text; $b.AutoSize = $true; $b.FlatStyle = 'Flat'; $b.ForeColor = $fg; $b.BackColor = [Drawing.Color]::FromArgb(58, 61, 70); $b.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(90, 95, 108); $b.Margin = '0,0,8,0'; $b.Add_Click($sb); [void]$bot.Controls.Add($b); $b }
  [void](Btn 'Open location' { $it = if ($lv.SelectedItems.Count) { $lv.SelectedItems[0] } else { $null }; if ($it -and $it.Tag.path) { $p = $it.Tag.path; if (Test-Path -LiteralPath $p -PathType Container) { Start-Process explorer.exe "`"$p`"" } elseif (Test-Path -LiteralPath $p) { Start-Process explorer.exe "/select,`"$p`"" } } }.GetNewClosure())
  [void](Btn 'Copy paths' { $sel = @($lv.CheckedItems) + @($lv.SelectedItems) | ForEach-Object { $_.Tag.path } | Where-Object { $_ } | Select-Object -Unique; if ($sel) { [Windows.Forms.Clipboard]::SetText(($sel -join "`r`n")); $info.Text = "Copied $(@($sel).Count) paths" } }.GetNewClosure())
  [void](Btn 'Export CSV...' { $d = New-Object Windows.Forms.SaveFileDialog; $d.Filter = 'CSV (*.csv)|*.csv'; $d.FileName = ('{0}-{1:yyyy-MM-dd-HHmm}.csv' -f ($res.title -replace '\W+', '-').ToLower(), (Get-Date)); $d.InitialDirectory = (Join-Path $script:AppHome 'reports')
      if ($d.ShowDialog($f) -eq 'OK') { $q = { param($v) '"' + ([string]$v).Replace('"', '""') + '"' }; $lines = @((@($res.columns | ForEach-Object { & $q $_[0] }) -join ','))
        foreach ($it in $lv.Items) { $lines += (@($it.SubItems | ForEach-Object { & $q $_.Text }) -join ',') }; Set-Content $d.FileName $lines -Encoding UTF8; $info.Text = "Saved $($d.FileName)" } }.GetNewClosure())
  if ($res.dupes) { [void](Btn $(if ($res.preview) { 'Check all but the kept one' } else { 'Check all but the oldest' }) { foreach ($it in $lv.Items) { $it.Checked = ($it.SubItems[1].Text -notlike 'keep*') } }.GetNewClosure()) }
  if ($res.recycle) { [void](Btn 'Uncheck all' { foreach ($it in $lv.Items) { $it.Checked = $false } }.GetNewClosure())
    $rb = Btn 'Send checked to Recycle Bin...' {
      $items = @($lv.CheckedItems | Where-Object { $_.Tag.canCheck -and $_.Tag.path }); if (-not $items.Count) { $info.Text = 'Nothing checked'; return }
      if ($res.dupes) { $groups = @{}; foreach ($it in $lv.Items) { $g = $it.Tag.group; if (-not $groups[$g]) { $groups[$g] = @(0, 0) }; $groups[$g][0]++; if ($it.Checked) { $groups[$g][1]++ } }
        $all = @($groups.Keys | Where-Object { $groups[$_][0] -eq $groups[$_][1] }); if ($all.Count) { [void][Windows.Forms.MessageBox]::Show($f, "Every copy is checked in group(s) $($all -join ', '). Leave at least one copy of each file unchecked.", 'Keep one copy', 'OK', 'Warning'); return } }
      $sz = 0.0; foreach ($it in $items) { $sz += $it.Tag.size }
      $ok = [Windows.Forms.MessageBox]::Show($f, ("Send {0:N0} item(s), {1}, to the Recycle Bin?`r`n`r`nYou can restore them from the Recycle Bin. If something is too big for the Recycle Bin, Windows will ask before deleting it permanently." -f $items.Count, (Fmt-Bytes $sz)), 'Send to Recycle Bin', 'OKCancel', 'Question')
      if ($ok -ne 'OK') { return }
      $paths = @($items | ForEach-Object { $_.Tag.path }); for ($i = 0; $i -lt $paths.Count; $i += 400) { [void][BPShell]::Recycle($f.Handle, [string[]]($paths[$i..([math]::Min($i + 399, $paths.Count - 1))])) }
      $gone = 0; foreach ($it in $items) { if (-not (Test-Path -LiteralPath $it.Tag.path)) { $gone++; Write-Op 'recycle' $it.Tag.path 'Recycle Bin'; $lv.Items.Remove($it) } }
      $info.Text = "Sent $gone of $($items.Count) to the Recycle Bin" + $(if ($gone -lt $items.Count) { ' (the rest were skipped or in use)' } else { '' }) }.GetNewClosure()
    $rb.ForeColor = [Drawing.Color]::FromArgb(255, 190, 150) }
  [void](Btn 'Close' { $f.Close() }.GetNewClosure()); $bot.Controls.Add($info)
  $f.Controls.Add($lv); if ($lv.Tag -is [Windows.Forms.PictureBox]) { $f.Controls.Add($lv.Tag) }; $f.Controls.Add($top); $f.Controls.Add($bot); & $upd; $f.Show($form)
  if ($env:BP_TOOLTEST) {   # test mode: picture of the results window, a row dump, then close everything
    if ($res.preview -and $lv.Items.Count) { $lv.Items[0].Selected = $true }; $f.Refresh(); [Windows.Forms.Application]::DoEvents(); $bmp = New-Object Drawing.Bitmap($f.Width, $f.Height); $f.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $f.Width, $f.Height))); $bmp.Save("$($env:BP_TOOLTEST)-$($res.title -replace '\W', '').png"); $bmp.Dispose()
    Set-Content "$($env:BP_TOOLTEST)-$($res.title -replace '\W', '').txt" (@($res.summary) + @($res.rows | ForEach-Object { "$([int]$_.check) $($_.cells -join ' | ')" })) -Encoding UTF8
    $script:ToolTestLeft--; if ($script:ToolTestLeft -le 0) { $form.Close() } } }
# ---------- space map: a folder's contents as boxes sized by space used; click to zoom in, Backspace or Up to go back ----------
$script:MapWin = $null
$script:MapPalette = @(@(70, 130, 200), @(60, 170, 150), @(200, 140, 60), @(150, 100, 190), @(200, 90, 100), @(110, 160, 70), @(70, 160, 190), @(190, 120, 160), @(160, 150, 90), @(100, 110, 180))
function Squarify($items, [double]$x, [double]$y, [double]$w, [double]$h) {   # squarified treemap: rows of boxes kept close to square
  $out = New-Object Collections.Generic.List[object]; $tot = 0.0; foreach ($it in $items) { $tot += $it.s }; if ($tot -le 0 -or $w -lt 2 -or $h -lt 2) { return , $out }
  $sc = $w * $h / $tot; $i = 0; $n = $items.Count
  while ($i -lt $n) { $short = [math]::Min($w, $h); $row = New-Object Collections.Generic.List[object]; $sum = 0.0; $mn = [double]::MaxValue; $mx = 0.0; $worst = [double]::MaxValue
    while ($i -lt $n) { $a = $items[$i].s * $sc; $ns = $sum + $a; $mn2 = [math]::Min($mn, $a); $mx2 = [math]::Max($mx, $a)
      $wr = [math]::Max($short * $short * $mx2 / ($ns * $ns), $ns * $ns / ($short * $short * [math]::Max($mn2, 1e-9))); if ($row.Count -and $wr -gt $worst) { break }
      $row.Add(@($items[$i], $a)); $sum = $ns; $mn = $mn2; $mx = $mx2; $worst = $wr; $i++ }
    if ($w -ge $h) { $cw = $sum / $h; $yy = $y; foreach ($e in $row) { $hh = $e[1] / $cw; $out.Add(@($e[0], (New-Object Drawing.RectangleF($x, $yy, $cw, $hh)))); $yy += $hh }; $x += $cw; $w -= $cw }
    else { $rh = $sum / $w; $xx = $x; foreach ($e in $row) { $ww = $e[1] / $rh; $out.Add(@($e[0], (New-Object Drawing.RectangleF($xx, $y, $ww, $rh)))); $xx += $ww }; $y += $rh; $h -= $rh } }
  , $out }
function Top-Kids($node, [int]$max) { if (-not $node.k) { return , @() }; $k = @($node.k | Sort-Object { - $_.s })
  if ($k.Count -le $max) { return , $k }; $rest = 0.0; foreach ($x in ($k | Select-Object -Skip ($max - 1))) { $rest += $x.s }
  , (@($k | Select-Object -First ($max - 1)) + @(@{ n = '{0} more items' -f ($k.Count - $max + 1); p = $node.p; s = $rest; t = 'files'; k = $null })) }
function Map-Cur { $script:MapStack[$script:MapStack.Count - 1] }
function Map-Layout($W, $H) {   # boxes for the current folder and, inside big folder boxes, their own contents; cached until the folder or size changes
  $cur = Map-Cur; $key = '{0}|{1}|{2}' -f $cur.p, $W, $H; if ($script:MapKey -eq $key) { return }; $script:MapKey = $key
  $boxes = New-Object Collections.Generic.List[object]; $hits = New-Object Collections.Generic.List[object]; $i = 0
  foreach ($e in (Squarify (Top-Kids $cur 150) 2 2 ($W - 4) ($H - 4))) { $n = $e[0]; $r = $e[1]; $c = $script:MapPalette[$i % $script:MapPalette.Count]; $i++
    $boxes.Add(@{ r = $r; n = $n; c = $c; lvl = 1 }); $hits.Add(@{ r = $r; node = $n; parent = $null })
    if ($n.t -eq 'dir' -and $n.k -and $r.Width -gt 80 -and $r.Height -gt 56) {
      foreach ($e2 in (Squarify (Top-Kids $n 60) ($r.X + 3) ($r.Y + 20) ($r.Width - 6) ($r.Height - 23))) { $boxes.Add(@{ r = $e2[1]; n = $e2[0]; c = $c; lvl = 2 }); $hits.Insert(0, @{ r = $e2[1]; node = $e2[0]; parent = $n }) } } }
  $script:MapBoxes = $boxes; $script:MapHits = $hits }
function Draw-SpaceMap($g, $size) { $W = $size.Width; $H = $size.Height; if ($W -lt 50 -or $H -lt 50) { return }; Map-Layout $W $H
  $g.SmoothingMode = 'None'; $g.TextRenderingHint = 'ClearTypeGridFit'; $fN = New-Object Drawing.Font('Segoe UI Semibold', 8.5); $fS = New-Object Drawing.Font('Segoe UI', 8)
  $edge = New-Object Drawing.Pen([Drawing.Color]::FromArgb(24, 25, 28)); $wb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(240, 240, 240)); $sb = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(200, 225, 225, 230))
  $sf = New-Object Drawing.StringFormat; $sf.Trimming = 'EllipsisCharacter'; $sf.FormatFlags = 'NoWrap'
  foreach ($b in $script:MapBoxes) { $r = $b.r; if ($r.Width -lt 1 -or $r.Height -lt 1) { continue }; $c = $b.c
    $k = if ($b.n.t -eq 'files') { 0.45 } elseif ($b.lvl -eq 2) { 0.8 } else { 0.62 }; $col = [Drawing.Color]::FromArgb([int]($c[0] * $k), [int]($c[1] * $k), [int]($c[2] * $k))
    if ($b.lvl -eq 2 -and $b.n.t -ne 'files') { $col = [Drawing.Color]::FromArgb([math]::Min(255, [int]($c[0] * 0.8 + 20)), [math]::Min(255, [int]($c[1] * 0.8 + 20)), [math]::Min(255, [int]($c[2] * 0.8 + 20))) }
    if ($r.Width -gt 3 -and $r.Height -gt 3) { $lg = New-Object Drawing.Drawing2D.LinearGradientBrush($r, [Drawing.Color]::FromArgb([math]::Min(255, $col.R + 25), [math]::Min(255, $col.G + 25), [math]::Min(255, $col.B + 25)), $col, 90); $g.FillRectangle($lg, $r); $lg.Dispose() }
    else { $fb = New-Object Drawing.SolidBrush($col); $g.FillRectangle($fb, $r); $fb.Dispose() }
    $g.DrawRectangle($edge, $r.X, $r.Y, $r.Width, $r.Height)
    if ($r.Width -gt 46 -and $r.Height -gt 15) { $g.DrawString($b.n.n, $fN, $wb, (New-Object Drawing.RectangleF(($r.X + 3), ($r.Y + 2), ($r.Width - 6), 15)), $sf)
      if ($b.lvl -eq 2 -or -not ($b.n.t -eq 'dir' -and $b.n.k -and $r.Width -gt 80 -and $r.Height -gt 56)) { if ($r.Height -gt 32) { $g.DrawString((Fmt-Bytes $b.n.s), $fS, $sb, (New-Object Drawing.RectangleF(($r.X + 3), ($r.Y + 16), ($r.Width - 6), 14)), $sf) } }
      else { $t = Fmt-Bytes $b.n.s; $ts = $g.MeasureString($t, $fS); if ($r.Width -gt $ts.Width + 90) { $g.DrawString($t, $fS, $sb, $r.Right - $ts.Width - 4, $r.Y + 3) } } } }
  if ($script:MapHot) { $hp = New-Object Drawing.Pen([Drawing.Color]::White, 2); $r = $script:MapHot.r; $g.DrawRectangle($hp, $r.X + 1, $r.Y + 1, $r.Width - 2, $r.Height - 2); $hp.Dispose() }
  $edge.Dispose(); $wb.Dispose(); $sb.Dispose(); $sf.Dispose(); $fN.Dispose(); $fS.Dispose() }
function Map-Hit($pt) { foreach ($h in $script:MapHits) { if ($h.r.Contains([float]$pt.X, [float]$pt.Y)) { return $h } }; $null }
function Map-Status { $u = $script:MapUi; $cur = Map-Cur; $u.up.Enabled = ($script:MapStack.Count -gt 1)
  $u.crumb.Text = '{0}    {1}' -f $cur.p, (Fmt-Bytes $cur.s)
  $h = $script:MapHot; $u.st.Text = $(if ($h) { $n = $h.node; '{0}   {1}   {2:N1}% of this view{3}' -f $(if ($n.t -eq 'files') { "$($n.n) in $($n.p)" } else { $n.p }), (Fmt-Bytes $n.s), (100 * $n.s / [math]::Max(1.0, $cur.s)), $(if ($n.t -eq 'dir' -and $n.k) { '   - click to zoom in' } else { '' }) } else { 'Click a folder to zoom in. Backspace or Up goes back. Right-click for actions.' }) }
function Map-Go($node) { if ($node) { $script:MapStack.Add($node) }; $script:MapHot = $null; $script:MapUi.pn.Invalidate(); Map-Status }
function Map-Zoom($h) { if (-not $h) { return }; $n = $h.node
  if ($n.t -eq 'dir' -and $n.k) { if ($h.parent) { $script:MapStack.Add($h.parent) }; Map-Go $n } elseif ($h.parent -and $h.parent.k) { Map-Go $h.parent } }
function Map-Up { if ($script:MapStack.Count -gt 1) { $script:MapStack.RemoveAt($script:MapStack.Count - 1); Map-Go $null } }
function Show-SpaceMap($res) {
  if ($script:MapWin -and -not $script:MapWin.IsDisposed) { $script:MapWin.Close() }
  $f = New-Object Windows.Forms.Form; $f.Text = "Space map - $($res.map.p) - $($script:AppName)"; $f.Size = New-Object Drawing.Size(1180, 760); $f.StartPosition = 'CenterParent'; $f.BackColor = $bg; $f.ForeColor = $fg; $f.Font = $font; if ($form.Icon) { $f.Icon = $form.Icon }
  $script:MapWin = $f; $script:MapStack = New-Object Collections.Generic.List[object]; $script:MapStack.Add($res.map); $script:MapKey = $null; $script:MapHot = $null
  $top = New-Object Windows.Forms.Panel; $top.Dock = 'Top'; $top.Height = 38; $top.BackColor = $panel; $top.Padding = '8,6,8,6'
  $up = New-Object Windows.Forms.Button; $up.Text = 'Up'; $up.Dock = 'Left'; $up.Width = 70; $up.FlatStyle = 'Flat'; $up.ForeColor = $fg; $up.BackColor = [Drawing.Color]::FromArgb(58, 61, 70); $up.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(90, 95, 108); $up.Add_Click({ Map-Up })
  $crumb = New-Object Windows.Forms.Label; $crumb.Dock = 'Fill'; $crumb.TextAlign = 'MiddleLeft'; $crumb.Padding = '10,0,0,0'; $crumb.Font = $hdrFont; $crumb.UseMnemonic = $false
  $top.Controls.Add($crumb); $top.Controls.Add($up)
  $st = New-Object Windows.Forms.Label; $st.Dock = 'Bottom'; $st.Height = 26; $st.Padding = '8,5,8,0'; $st.ForeColor = $dim; $st.BackColor = $panel; $st.UseMnemonic = $false
  $pn = New-Object Windows.Forms.Panel; $pn.Dock = 'Fill'; $pn.BackColor = [Drawing.Color]::FromArgb(24, 25, 28); Set-DoubleBuffered $pn
  $script:MapUi = @{ pn = $pn; crumb = $crumb; st = $st; up = $up }
  $pn.Add_Paint({ param($s, $e) Draw-SpaceMap $e.Graphics $s.ClientSize }); $pn.Add_Resize({ param($s) $s.Invalidate() })
  $pn.Add_MouseMove({ param($s, $e) $h = Map-Hit $e.Location; if ($h -ne $script:MapHot) { $script:MapHot = $h; Map-Status; $s.Invalidate() } })
  $pn.Add_MouseLeave({ param($s) $script:MapHot = $null; Map-Status; $s.Invalidate() })
  $pn.Add_MouseClick({ param($s, $e) $h = Map-Hit $e.Location; if ($e.Button -eq 'Right') { Show-MapMenu $h $e.Location } elseif ($e.Button -eq 'Left') { Map-Zoom $h } })
  $f.KeyPreview = $true; $f.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Back') { Map-Up } })
  $f.Controls.Add($pn); $f.Controls.Add($top); $f.Controls.Add($st); Map-Status; $f.Show($form)
  if ($env:BP_TOOLTEST) { $f.Refresh(); [Windows.Forms.Application]::DoEvents(); $bmp = New-Object Drawing.Bitmap($f.Width, $f.Height); $f.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $f.Width, $f.Height))); $bmp.Save("$($env:BP_TOOLTEST)-SpaceMap.png")
    $big = @($script:MapHits | Where-Object { $_.node.t -eq 'dir' -and $_.node.k -and -not $_.parent } | Select-Object -First 1); if ($big) { Map-Zoom $big[0]; $f.Refresh(); [Windows.Forms.Application]::DoEvents(); $f.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $f.Width, $f.Height))); $bmp.Save("$($env:BP_TOOLTEST)-SpaceMap-zoomed.png") }
    $bmp.Dispose(); $script:ToolTestLeft--; if ($script:ToolTestLeft -le 0) { $form.Close() } } }
# backup alerts: a tray balloon when a new problem appears (File History or Backblaze overdue, drive nearly full)
$script:Tray = New-Object Windows.Forms.NotifyIcon; $script:Tray.Icon = $(if ($form.Icon) { $form.Icon } else { [Drawing.SystemIcons]::Information }); $script:Tray.Text = $script:AppName; $script:Tray.Visible = $true
$script:Tray.Add_DoubleClick({ $form.WindowState = 'Normal'; $form.Activate() }); $form.Add_FormClosed({ $script:Tray.Visible = $false; $script:Tray.Dispose() })
$script:AlertSeen = @{}
function Check-Alerts { foreach ($l in $script:Letters) { $fr = $script:DFree[$l]; if ($fr -and $fr.size -gt 0 -and $fr.free / $fr.size -lt 0.05) { $script:Alerts["full$l"] = '{0}: is nearly full - {1} free' -f $l, (Fmt-Bytes $fr.free) } else { $script:Alerts.Remove("full$l") } }
  foreach ($k in @($script:Alerts.Keys)) { if (-not $script:AlertSeen[$k]) { $script:AlertSeen[$k] = $true; $script:Tray.ShowBalloonTip(8000, "$($script:AppName): backup alert", $script:Alerts[$k], 'Warning') } }
  foreach ($k in @($script:AlertSeen.Keys)) { if (-not $script:Alerts.ContainsKey($k)) { $script:AlertSeen.Remove($k) } } }

# ---------- menu bar: File, View, Widgets, Tools, Help ----------
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System.Drawing; using System.Windows.Forms;
public class OmDarkColors : ProfessionalColorTable {
  static Color Bar = Color.FromArgb(43, 44, 48), Drop = Color.FromArgb(36, 37, 41), Hot = Color.FromArgb(40, 90, 150), Edge = Color.FromArgb(70, 72, 78);
  public override Color MenuStripGradientBegin { get { return Bar; } } public override Color MenuStripGradientEnd { get { return Bar; } }
  public override Color ToolStripDropDownBackground { get { return Drop; } } public override Color MenuBorder { get { return Edge; } }
  public override Color ImageMarginGradientBegin { get { return Drop; } } public override Color ImageMarginGradientMiddle { get { return Drop; } } public override Color ImageMarginGradientEnd { get { return Drop; } }
  public override Color MenuItemSelected { get { return Hot; } } public override Color MenuItemBorder { get { return Hot; } }
  public override Color MenuItemSelectedGradientBegin { get { return Hot; } } public override Color MenuItemSelectedGradientEnd { get { return Hot; } }
  public override Color MenuItemPressedGradientBegin { get { return Drop; } } public override Color MenuItemPressedGradientMiddle { get { return Drop; } } public override Color MenuItemPressedGradientEnd { get { return Drop; } }
  public override Color SeparatorDark { get { return Edge; } } public override Color SeparatorLight { get { return Drop; } }
  public override Color CheckBackground { get { return Color.FromArgb(60, 110, 170); } } public override Color CheckSelectedBackground { get { return Color.FromArgb(70, 125, 190); } } public override Color CheckPressedBackground { get { return Color.FromArgb(70, 125, 190); } }
}
'@
$menu = New-Object Windows.Forms.MenuStrip; $menu.BackColor = $panel; $menu.ForeColor = $fg; $menu.Font = $font
$menu.Renderer = New-Object Windows.Forms.ToolStripProfessionalRenderer((New-Object OmDarkColors))
function New-Item2($parent, [string]$text, [scriptblock]$onClick, [string]$keys) {
  $i = New-Object Windows.Forms.ToolStripMenuItem($text); $i.ForeColor = $fg
  if ($keys) { $i.ShortcutKeys = [Windows.Forms.Keys]$keys; if ($keys -eq 'F1') { $i.ShortcutKeyDisplayString = 'F1' } }
  if ($onClick) { $i.Add_Click($onClick) }; [void]$parent.DropDownItems.Add($i); $i }
function Add-Sep($parent) { [void]$parent.DropDownItems.Add((New-Object Windows.Forms.ToolStripSeparator)) }
function New-Top([string]$text) { $t = New-Object Windows.Forms.ToolStripMenuItem($text); $t.ForeColor = $fg; [void]$menu.Items.Add($t); $t.DropDown.BackColor = [Drawing.Color]::FromArgb(36, 37, 41); $t }
function Save-Dialog([string]$filter, [string]$name) { $d = New-Object Windows.Forms.SaveFileDialog; $d.Filter = $filter; $d.FileName = $name; $d.InitialDirectory = $script:Root; if ($d.ShowDialog($form) -eq 'OK') { $d.FileName } }
function Show-Info([string]$title, [string]$text) { [void][Windows.Forms.MessageBox]::Show($form, $text, $title, 'OK', 'Information') }

# --- File ---
$mFile = New-Top '&File'
[void](New-Item2 $mFile '&Open Backup Prospector folder' { Start-Process explorer.exe "`"$($script:AppHome)`"" } 'Control, O')
[void](New-Item2 $mFile 'Edit &settings (jobs and logs to watch)...' { Start-Process notepad.exe "`"$($script:SettingsFile)`"" })
[void](New-Item2 $mFile 'Open selected in &Explorer' { $open.PerformClick() } 'Control, E')
Add-Sep $mFile
[void](New-Item2 $mFile 'E&xport live log...' {
    $p = Save-Dialog 'Tab-separated (*.tsv)|*.tsv|Text (*.txt)|*.txt' ('file-operations-{0:yyyy-MM-dd-HHmm}.tsv' -f (Get-Date)); if (-not $p) { return }
    $cols = @($log.Columns | ForEach-Object { $_.Text }) -join "`t"
    $rows = foreach ($it in $log.Items) { @($it.SubItems | ForEach-Object { $_.Text }) -join "`t" }
    Set-Content $p (@($cols) + @($rows)) -Encoding UTF8; $status.Text = "Exported $($log.Items.Count) rows to $p" } 'Control, S')
[void](New-Item2 $mFile 'Save &picture of window...' {
    $p = Save-Dialog 'PNG image (*.png)|*.png' ('backup-prospector-{0:yyyy-MM-dd-HHmm}.png' -f (Get-Date)); if (-not $p) { return }
    $bmp = New-Object Drawing.Bitmap($form.Width, $form.Height); $form.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height))); $bmp.Save($p); $bmp.Dispose(); $status.Text = "Saved $p" } 'Control, P')
Add-Sep $mFile
[void](New-Item2 $mFile 'Save layout &as...' { $p = Save-Dialog 'Layout (*.json)|*.json' 'my-layout.json'; if ($p) { Save-Layout $p; $status.Text = "Layout saved to $p" } })
[void](New-Item2 $mFile '&Load layout...' { $d = New-Object Windows.Forms.OpenFileDialog; $d.Filter = 'Layout (*.json)|*.json'; $d.InitialDirectory = $script:AppHome
    if ($d.ShowDialog($form) -eq 'OK') { Load-Layout $d.FileName; Save-Layout; $status.Text = "Layout loaded from $($d.FileName)" } })
Add-Sep $mFile
[void](New-Item2 $mFile 'E&xit' { $form.Close() } 'Alt, F4')

# --- View ---
$mView = New-Top '&View'
$vRefresh = New-Item2 $mView '&Refresh now' { Update-Drives; Update-Jobs; Update-Log; Update-Activity; Update-Backups; $status.Text = 'Refreshed {0:T}' -f (Get-Date) } 'F5'
$vPause = New-Item2 $mView '&Pause updates' { $vPause.Checked = -not $vPause.Checked; if ($vPause.Checked) { $timer.Stop(); $status.Text = 'Updates paused (View > Pause updates to resume)' } else { $timer.Start(); $status.Text = 'Updates resumed' } } 'Control, Space'
$vRate = New-Item2 $mView 'Update &interval' $null
foreach ($sec in 1, 2, 5) { $ri = New-Item2 $vRate "$sec second$(if ($sec -gt 1) { 's' })" $null; $ri.Tag = $sec; $ri.Checked = ($sec -eq 1)
  $ri.Add_Click({ param($s) $timer.Interval = 1000 * $s.Tag; foreach ($x in $vRate.DropDownItems) { $x.Checked = ($x -eq $s) } }) }
Add-Sep $mView
$vGrid = New-Item2 $mView 'Show &grid' { $showGrid.Checked = -not $showGrid.Checked } 'Control, G'
$vSize = New-Item2 $mView 'Grid si&ze' $null
foreach ($gs in '10', '20', '40') { $gi = New-Item2 $vSize "$gs px" $null; $gi.Tag = $gs; $gi.Add_Click({ param($s) $gridBox.SelectedItem = $s.Tag }) }
$vLock = New-Item2 $mView '&Lock layout' { $lock.Checked = -not $lock.Checked } 'Control, L'
[void](New-Item2 $mView 'Rese&t layout' { $reset.PerformClick() } 'Control, R')
Add-Sep $mView
$vAnim = New-Item2 $mView 'Flow map &animation' { $vAnim.Checked = -not $vAnim.Checked; if ($vAnim.Checked) { $anim.Start() } else { $anim.Stop(); $flow.Invalidate() } }; $vAnim.Checked = $true
$vProsp = New-Item2 $mView 'Flow map &prospector' { $script:ShowProspector = -not $script:ShowProspector; $vProsp.Checked = $script:ShowProspector; $flow.Invalidate() }; $vProsp.Checked = $true
$vArr = New-Item2 $mView 'Flow map a&rrangement' $null
foreach ($pn in $script:Presets.Keys) { $ai = New-Item2 $vArr $pn $null; $ai.Tag = $pn; $ai.Add_Click({ param($s) Set-Preset $s.Tag }) }
$vArr.Add_DropDownOpening({ foreach ($x in $vArr.DropDownItems) { $x.Checked = ($x.Tag -eq $script:Preset) } })
$vTool = New-Item2 $mView 'T&oolbar' { $bar0.Visible = -not $bar0.Visible };
$vTop = New-Item2 $mView 'Always on to&p' { $form.TopMost = -not $form.TopMost } 'Control, T'
$vFull = New-Item2 $mView '&Full screen' {
    if ($form.FormBorderStyle -ne 'None') { $script:PrevBounds = $form.Bounds; $script:PrevState = $form.WindowState; $form.WindowState = 'Normal'; $form.FormBorderStyle = 'None'; $form.Bounds = [Windows.Forms.Screen]::FromControl($form).Bounds }
    else { $form.FormBorderStyle = 'Sizable'; $form.Bounds = $script:PrevBounds; $form.WindowState = $script:PrevState } } 'F11'
$mView.Add_DropDownOpening({
  $vGrid.Checked = $showGrid.Checked; $vLock.Checked = $lock.Checked; $vTool.Checked = $bar0.Visible; $vTop.Checked = $form.TopMost; $vFull.Checked = ($form.FormBorderStyle -eq 'None')
  foreach ($x in $vSize.DropDownItems) { $x.Checked = ($x.Tag -eq [string]$gridBox.SelectedItem) } })

# --- Widgets: one switch per widget ---
$mWid = New-Top '&Widgets'
$script:WidgetItems = @{}; $n = 0
foreach ($k in $script:Default.Keys) { $n++; $w = $script:Widgets[$k]; $title = $w.Controls['header'].Text.Trim()
  $wi = New-Item2 $mWid $title $null $(if ($n -le 9) { "Control, D$n" }); $wi.Tag = $k
  $wi.Add_Click({ param($s) if ($script:Widgets[$s.Tag].Visible) { Close-Widget $s.Tag } else { Restore-Widget $s.Tag } })
  $script:WidgetItems[$k] = $wi }
Add-Sep $mWid
[void](New-Item2 $mWid '&Show all' { foreach ($k in @($script:Widgets.Keys)) { if (-not $script:Widgets[$k].Visible) { Restore-Widget $k } } } 'Control, Shift, A')
[void](New-Item2 $mWid 'Minimize &all' { foreach ($k in @($script:Widgets.Keys)) { if ($script:Widgets[$k].Visible) { Minimize-Widget $k } } } 'Control, Shift, M')
$mWid.Add_DropDownOpening({ foreach ($k in $script:WidgetItems.Keys) { $script:WidgetItems[$k].CheckState = $(if ($script:Widgets[$k].Visible) { 'Checked' } elseif ($script:Minimized.Contains($k)) { 'Indeterminate' } else { 'Unchecked' }) } })

# --- Tools ---
$mTools = New-Top '&Tools'
[void](New-Item2 $mTools 'Find &duplicate files...' { $r = Pick-Folder 'Find duplicate files in this folder (and everything inside it)'; if ($r) { Start-Dupes $r } } 'Control, Shift, D')
[void](New-Item2 $mTools 'Find s&imilar photos...' { $r = Pick-Folder 'Find look-alike photos in this folder (and everything inside it)'; if ($r) { Start-Similar $r } } 'Control, Shift, I')
[void](New-Item2 $mTools 'Find &space hogs...' { $r = Pick-Folder 'Measure this folder (or a whole drive)'; if ($r) { Start-Tool 'hogs' 'Space hogs' @($r) $null } } 'Control, Shift, H')
[void](New-Item2 $mTools 'Space &map...' { $r = Pick-Folder 'Map the space used in this folder (or a whole drive)'; if ($r) { Start-SpaceMap $r } } 'Control, Shift, S')
[void](New-Item2 $mTools 'Find &empty folders...' { $r = Pick-Folder 'Find empty folders inside this folder'; if ($r) { Start-Tool 'empty' 'Empty folders' @($r) $null } })
[void](New-Item2 $mTools '&Compare folders (check a backup)...' { $a = Pick-Folder 'Step 1 of 2: choose the ORIGINAL folder'; if (-not $a) { return }; $b = Pick-Folder 'Step 2 of 2: choose its BACKUP copy'; if ($b) { Start-Tool 'compare' 'Compare folders' @($a, $b) $null } })
Add-Sep $mTools
[void](New-Item2 $mTools 'Drive &health report' { Get-DriveHealth })
function Check-BackupsNow { Update-Backups; Update-Drives; Check-Alerts
  Show-Info 'Backup check' $(if ($script:Alerts.Count) { (@($script:Alerts.Values) | ForEach-Object { "- $_" }) -join "`r`n" } else { 'All good: no overdue backups and no nearly-full drives.' }) }
[void](New-Item2 $mTools 'Check &backups now' { Check-BackupsNow })
[void](New-Item2 $mTools 'Check File History backup (sample &files)...' { Start-FhCheck })
Add-Sep $mTools
$tCancel = New-Item2 $mTools 'Ca&ncel the running tool' { if ($script:ToolRun) { $script:ToolRun.ps.Stop(); $status.Text = "Cancelling $($script:ToolRun.label)..." } }
$mTools.Add_DropDownOpening({ $tCancel.Enabled = [bool]$script:ToolRun; $tCancel.Text = $(if ($script:ToolRun) { "Ca&ncel $($script:ToolRun.label)" } else { 'Ca&ncel the running tool' }) })

# --- Help ---
$mHelp = New-Top '&Help'
[void](New-Item2 $mHelp '&Quick guide' { Show-Info "$($script:AppName) - quick guide" (@(
      'A live dashboard for your drives and backups. It only reads; files are changed only when you choose a Tools action and confirm it, and even then they go to the Recycle Bin.', '',
      'FLOW MAP', '  Every drive is a card: HDD = platter, SSD = chip; the bar is space used (orange > 75%, red > 90%). Hover a card for details; click to pin it.',
      '  Arrows: blue = moving, green = copying, purple = File History, the cloud colour = online backup or cloud drive. Pick an arrangement under the map.', '',
      'ONLINE BACKUP', '  The button at the left of the taskbar picks the service shown on the map (Backblaze, OneDrive, Dropbox and 10 more), links an account on its own sign-in page, and monitors its app.', '',
      'WIDGETS', '  Drag by the title bar, resize from the corner. Neighbours move aside. The buttons in each title minimize it to the taskbar or close it (Widgets menu brings it back).', '',
      'TOOLS', '  Duplicates, similar photos, space hogs, space map, empty folders, folder compare, a File History backup check and drive health. Scans run in the background; results open in their own window.', '',
      'RIGHT-CLICK', '  Drives, the cloud, folders, files, jobs, log lines, the Backups widget, results and widget titles all have a right-click menu with the actions that fit them.', '',
      'YOUR OWN SCRIPTS', '  Any script can show progress here: write "done/total message" (or "DONE message") to a *-progress.txt file in a job folder, and tab-separated action/from/to lines to a watched log. File > Edit settings lists both.') -join "`r`n") } 'F1')
[void](New-Item2 $mHelp '&Keyboard shortcuts' { Show-Info 'Keyboard shortcuts' (@(
      'F5            Refresh now', 'Ctrl+Space    Pause / resume updates', 'F11           Full screen', 'Ctrl+T        Always on top',
      'Ctrl+G        Show grid', 'Ctrl+L        Lock layout', 'Ctrl+R        Reset layout', 'Ctrl+1 ... 8  Show / hide a widget',
      'Ctrl+Shift+A  Show all widgets', 'Ctrl+Shift+M  Minimize all widgets', 'Ctrl+Shift+D  Find duplicate files', 'Ctrl+Shift+I  Find similar photos', 'Ctrl+Shift+H  Find space hogs', 'Ctrl+Shift+S  Space map',
      'Ctrl+O        Open Backup Prospector folder', 'Ctrl+E        Open selected in Explorer', 'Ctrl+S        Export live log', 'Ctrl+P        Save picture of window', 'F1            Quick guide') -join "`r`n") })
Add-Sep $mHelp
[void](New-Item2 $mHelp 'Open &reports folder' { Start-Process explorer.exe "`"$(Join-Path $script:AppHome 'reports')`"" })
[void](New-Item2 $mHelp 'Open &layout file' { if (Test-Path $script:LayoutFile) { Start-Process notepad.exe "`"$($script:LayoutFile)`"" } })
[void](New-Item2 $mHelp 'Project &website' { Start-Process 'https://github.com/bradchanderson/BackupProspector' })
Add-Sep $mHelp
[void](New-Item2 $mHelp '&About' { Show-Info "About $($script:AppName)" ("$($script:AppName) $($script:Version)`r`nA live dashboard for drives, backups and file jobs on Windows.`r`n`r`nData folder: $($script:AppHome)`r`nRunning from: $(if ($env:BP_EXE) { $env:BP_EXE } else { $PSCommandPath })`r`nPowerShell $($PSVersionTable.PSVersion)`r`n`r`nMIT licence. Backblaze and the other service names are trademarks of their owners; their logos are not included.") })

# ---------- right-click menus: drives, the cloud, files and folders, jobs, log lines, backups, results and widget titles ----------
# Handlers read what was right-clicked from $script:CtxPath / CtxNode / CtxItem, set when the menu opens.
function New-Ctx { $m = New-Object Windows.Forms.ContextMenuStrip; $m.Renderer = New-Object Windows.Forms.ToolStripProfessionalRenderer((New-Object OmDarkColors)); $m.ShowImageMargin = $false
  $m.BackColor = [Drawing.Color]::FromArgb(36, 37, 41); $m.ForeColor = $fg; $m.Font = $font; $m }
function Add-Ctx($m, [string]$text, [scriptblock]$sb, [bool]$enabled = $true) {
  if ($text -eq '-') { [void]$m.Items.Add((New-Object Windows.Forms.ToolStripSeparator)); return }
  $i = New-Object Windows.Forms.ToolStripMenuItem($text); $i.ForeColor = $fg; $i.Enabled = $enabled; if ($sb) { $i.Add_Click($sb) }; [void]$m.Items.Add($i); $i }
function Open-Path([string]$p) { if (Test-Path -LiteralPath $p -PathType Container) { Start-Process explorer.exe "`"$p`"" } elseif (Test-Path -LiteralPath $p) { Start-Process -FilePath $p } else { $status.Text = "Not found: $p" } }
function Show-InExplorer([string]$p) { if (Test-Path -LiteralPath $p) { Start-Process explorer.exe "/select,`"$p`"" } else { $par = Split-Path $p -Parent; if ($par -and (Test-Path -LiteralPath $par)) { Start-Process explorer.exe "`"$par`"" } else { $status.Text = "Not found: $p" } } }
function Show-Properties([string]$p) { try { $sh = New-Object -ComObject Shell.Application; $par = Split-Path $p -Parent
    $it = if ($par) { $sh.NameSpace($par).ParseName((Split-Path $p -Leaf)) } else { $sh.NameSpace(17).ParseName($p) }; $it.InvokeVerb('properties') } catch { $status.Text = "No properties for $p" } }
function Copy-Text([string]$t, [string]$what) { if ($t) { [Windows.Forms.Clipboard]::SetText($t); $status.Text = "Copied $what" } }
function Add-ToolItems($m) {   # tools that run on the folder in $script:CtxPath
  $null = Add-Ctx $m 'Space map' { Start-SpaceMap $script:CtxPath }
  $null = Add-Ctx $m 'Find space hogs' { Start-Tool 'hogs' 'Space hogs' @($script:CtxPath) $null }
  $null = Add-Ctx $m 'Find duplicate files...' { Start-Dupes $script:CtxPath }
  $null = Add-Ctx $m 'Find similar photos...' { Start-Similar $script:CtxPath }
  $null = Add-Ctx $m 'Find empty folders' { Start-Tool 'empty' 'Empty folders' @($script:CtxPath) $null }
  $null = Add-Ctx $m 'Compare with its backup...' { $b = Pick-Folder "Choose the BACKUP copy of $($script:CtxPath)"; if ($b) { Start-Tool 'compare' 'Compare folders' @($script:CtxPath, $b) $null } } }
function Add-PathItems($m, [string]$path) { $script:CtxPath = $path; $isDir = Test-Path -LiteralPath $path -PathType Container
  $null = Add-Ctx $m 'Open' { Open-Path $script:CtxPath }
  $null = Add-Ctx $m 'Show in Explorer' { Show-InExplorer $script:CtxPath }
  $null = Add-Ctx $m 'Copy path' { Copy-Text $script:CtxPath $script:CtxPath }
  if ($isDir) { Add-Ctx $m '-'; Add-ToolItems $m }
  Add-Ctx $m '-'; $null = Add-Ctx $m 'Properties' { Show-Properties $script:CtxPath } }
function Add-DriveItems($m, [string]$k) { $script:CtxNode = $k; $script:CtxPath = "${k}:\"
  $null = Add-Ctx $m "Open ${k}: in Explorer" { Open-Path $script:CtxPath }
  $null = Add-Ctx $m $(if ($script:PinNode -eq $k) { 'Unpin info card' } else { 'Pin info card on the flow map' }) { $script:PinNode = $(if ($script:PinNode -eq $script:CtxNode) { $null } else { $script:CtxNode }); $flow.Invalidate() }
  $null = Add-Ctx $m 'Copy drive details' { $i = Get-CardInfo $script:CtxNode; Copy-Text ((@($i.title, $i.sub) + @($i.rows | ForEach-Object { "$($_[0]): $($_[1])" })) -join "`r`n") "$($script:CtxNode): details" }
  Add-Ctx $m '-'; Add-ToolItems $m
  Add-Ctx $m '-'; $null = Add-Ctx $m 'Drive health report' { Get-DriveHealth }
  if ($script:Fh -and $script:Fh.configured -and ($script:Fh.targetLetter -eq $k -or $script:Fh.sourceLetters -contains $k)) { $null = Add-Ctx $m 'Check File History backup...' { Start-FhCheck } }
  Add-Ctx $m '-'; $null = Add-Ctx $m 'Properties' { Show-Properties $script:CtxPath } }
function Show-FlowMenu($k, $pt) { $m = New-Ctx
  if ($k -and $k -ne 'CLOUD') { Add-DriveItems $m $k }
  elseif ($k -eq 'CLOUD') { $script:CtxNode = 'CLOUD'; $cs = Get-CloudStatus $script:Primary
    $null = Add-Ctx $m $(if ($script:PinNode -eq 'CLOUD') { 'Unpin info card' } else { 'Pin info card' }) { $script:PinNode = $(if ($script:PinNode -eq 'CLOUD') { $null } else { 'CLOUD' }); $flow.Invalidate() }
    if ($cs.folder) { $script:CtxPath = $cs.folder; $null = Add-Ctx $m "Open the $($cs.name) folder" { Open-Path $script:CtxPath } }
    $null = Add-Ctx $m "Open the $($cs.name) sign-in page" { Start-Process $script:CloudCatalog[$script:Primary].signin }
    $null = Add-Ctx $m 'Online backup services...' { Show-CloudMenu } }
  else { $arr = Add-Ctx $m 'Arrangement' $null
    foreach ($pn in $script:Presets.Keys) { $ai = New-Object Windows.Forms.ToolStripMenuItem($pn); $ai.ForeColor = $fg; $ai.Tag = $pn; $ai.Checked = ($pn -eq $script:Preset); $ai.Add_Click({ param($s) Set-Preset $s.Tag }); [void]$arr.DropDownItems.Add($ai) }
    $arr.DropDown.BackColor = [Drawing.Color]::FromArgb(36, 37, 41)
    $a = Add-Ctx $m 'Animation' { $vAnim.PerformClick() }; $a.Checked = $vAnim.Checked
    $p = Add-Ctx $m 'Prospector' { $vProsp.PerformClick() }; $p.Checked = $vProsp.Checked
    Add-Ctx $m '-'; $null = Add-Ctx $m 'Save picture of the flow map...' { $p = Save-Dialog 'PNG image (*.png)|*.png' ('flow-map-{0:yyyy-MM-dd-HHmm}.png' -f (Get-Date)); if ($p) { $bmp = New-Object Drawing.Bitmap($flow.Width, $flow.Height); $flow.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $flow.Width, $flow.Height))); $bmp.Save($p); $bmp.Dispose(); $status.Text = "Saved $p" } } }
  $script:CtxMenu = $m; $m.Show($flow, $pt) }
$flow.Add_MouseUp({ param($s, $e) if ($e.Button -eq 'Right') { Show-FlowMenu (Hit-Node $e.Location) $e.Location } })
# files widget: folder tree and file list
$tree.Add_NodeMouseClick({ param($s, $e) if ($e.Button -eq 'Right' -and $e.Node.Tag) { $tree.SelectedNode = $e.Node; $m = New-Ctx; Add-PathItems $m $e.Node.Tag; $script:CtxMenu = $m; $m.Show($tree, $e.Location) } })
$files.Add_MouseUp({ param($s, $e) if ($e.Button -ne 'Right') { return }; $it = $files.GetItemAt($e.X, $e.Y); if (-not $it) { return }
  if (-not $it.Selected) { foreach ($x in @($files.SelectedItems)) { $x.Selected = $false }; $it.Selected = $true }
  $m = New-Ctx; Add-PathItems $m $it.Tag; $script:CtxMenu = $m; $m.Show($files, $e.Location) })
# jobs list
$jobs.Add_MouseUp({ param($s, $e) if ($e.Button -ne 'Right') { return }; $it = $jobs.GetItemAt($e.X, $e.Y); if (-not $it) { return }; $it.Selected = $true; $script:CtxItem = $it; $m = New-Ctx
  $null = Add-Ctx $m 'Show progress file in Explorer' { Show-InExplorer $script:CtxItem.Tag }
  $null = Add-Ctx $m 'Open progress file' { Start-Process notepad.exe "`"$($script:CtxItem.Tag)`"" }
  $null = Add-Ctx $m 'Copy status' { Copy-Text ('{0}: {1}' -f $script:CtxItem.Text, $script:CtxItem.SubItems[3].Text) 'job status' }
  if ($script:ToolRun -and $script:ToolRun.id -eq $it.Text) { Add-Ctx $m '-'; $null = Add-Ctx $m "Cancel $($script:ToolRun.label)" { if ($script:ToolRun) { $script:ToolRun.ps.Stop() } } }
  $script:CtxMenu = $m; $m.Show($jobs, $e.Location) })
# live log
$log.Add_MouseUp({ param($s, $e) if ($e.Button -ne 'Right') { return }; $it = $log.GetItemAt($e.X, $e.Y); if (-not $it) { return }; $it.Selected = $true; $script:CtxItem = $it; $m = New-Ctx
  $from = $it.SubItems[3].Text; $to = $it.SubItems[4].Text
  $null = Add-Ctx $m 'Show "From" in Explorer' { Show-InExplorer $script:CtxItem.SubItems[3].Text } ($from -match '^[A-Za-z]:\\|^\\\\')
  $null = Add-Ctx $m 'Show "To" in Explorer' { Show-InExplorer $script:CtxItem.SubItems[4].Text } ($to -match '^[A-Za-z]:\\|^\\\\')
  $null = Add-Ctx $m 'Copy row' { Copy-Text ((@($script:CtxItem.SubItems | ForEach-Object { $_.Text })) -join "`t") 'the log row' }
  $null = Add-Ctx $m 'Copy selected rows' { Copy-Text ((@($log.SelectedItems | ForEach-Object { (@($_.SubItems | ForEach-Object { $_.Text })) -join "`t" })) -join "`r`n") "$($log.SelectedItems.Count) rows" }
  Add-Ctx $m '-'; $null = Add-Ctx $m 'Open this log file' { if ($script:CtxItem.Tag) { Start-Process notepad.exe "`"$($script:CtxItem.Tag)`"" } } ([bool]$it.Tag)
  $null = Add-Ctx $m 'Clear the view' { $log.Items.Clear() }
  $script:CtxMenu = $m; $m.Show($log, $e.Location) })
# drives widget: every label and bar of a drive row
foreach ($c in $drives.Controls) { $c.Add_MouseUp({ param($s, $e) if ($e.Button -eq 'Right' -and $s.Tag) { $m = New-Ctx; Add-DriveItems $m $s.Tag; $script:CtxMenu = $m; $m.Show($s, $e.Location) } }) }
# backups widget
$bkMenu = { param($s, $e) if ($e.Button -ne 'Right') { return }; $m = New-Ctx
  $null = Add-Ctx $m 'Check backups now' { Check-BackupsNow }
  $null = Add-Ctx $m 'Check File History backup (sample files)...' { Start-FhCheck }
  $null = Add-Ctx $m 'Open File History settings' { Start-Process control.exe '/name Microsoft.FileHistory' }
  if ($script:Fh -and $script:Fh.targetRoot -and (Test-Path -LiteralPath $script:Fh.targetRoot)) { $null = Add-Ctx $m 'Open the File History backup folder' { Open-Path $script:Fh.targetRoot } }
  $bz = Join-Path ${env:ProgramFiles(x86)} 'Backblaze\bzbui.exe'; if (Test-Path $bz) { Add-Ctx $m '-'; $null = Add-Ctx $m 'Open Backblaze' { Start-Process (Join-Path ${env:ProgramFiles(x86)} 'Backblaze\bzbui.exe') } }
  $script:CtxMenu = $m; $m.Show($s, $e.Location) }
$bk.Add_MouseUp($bkMenu); foreach ($c in $bk.Controls) { $c.Add_MouseUp($bkMenu) }
# widget title bars
foreach ($k in @($script:Widgets.Keys)) { $script:Widgets[$k].Controls['header'].Add_MouseUp({ param($s, $e) if ($e.Button -ne 'Right') { return }; $script:CtxNode = $s.Tag.Tag; $m = New-Ctx
    $null = Add-Ctx $m 'Minimize to the taskbar' { Minimize-Widget $script:CtxNode }
    $null = Add-Ctx $m 'Close' { Close-Widget $script:CtxNode }
    Add-Ctx $m '-'; $null = Add-Ctx $m 'Show all widgets' { foreach ($w in @($script:Widgets.Keys)) { if (-not $script:Widgets[$w].Visible) { Restore-Widget $w } } }
    $null = Add-Ctx $m 'Reset layout' { $reset.PerformClick() }
    $script:CtxMenu = $m; $m.Show($s, $e.Location) }) }
# results windows (the handler is attached in Show-Results)
function Show-ResultsMenu($lv, $e) { $it = $lv.GetItemAt($e.X, $e.Y); if (-not $it) { return }
  if (-not $it.Selected) { foreach ($x in @($lv.SelectedItems)) { $x.Selected = $false }; $it.Selected = $true }
  $script:CtxList = $lv; $m = New-Ctx
  if ($it.Tag.path) { Add-PathItems $m $it.Tag.path; Add-Ctx $m '-' }
  $null = Add-Ctx $m 'Copy row' { Copy-Text ((@($script:CtxList.SelectedItems[0].SubItems | ForEach-Object { $_.Text })) -join "`t") 'the row' }
  if ($lv.CheckBoxes) { $null = Add-Ctx $m 'Check selected' { foreach ($x in @($script:CtxList.SelectedItems)) { $x.Checked = $true } }
    $null = Add-Ctx $m 'Uncheck selected' { foreach ($x in @($script:CtxList.SelectedItems)) { $x.Checked = $false } } }
  $script:CtxMenu = $m; $m.Show($lv, $e.Location) }
# space map (called from its mouse handler)
function Show-MapMenu($h, $pt) { $m = New-Ctx; $n = if ($h) { $h.node } else { Map-Cur }
  if ($h -and (($n.t -eq 'dir' -and $n.k) -or ($h.parent -and $h.parent.k))) { $script:CtxItem = $h; $null = Add-Ctx $m 'Zoom in' { Map-Zoom $script:CtxItem } }
  $null = Add-Ctx $m 'Up one level' { Map-Up } ($script:MapStack.Count -gt 1)
  $null = Add-Ctx $m 'Back to the top' { while ($script:MapStack.Count -gt 1) { $script:MapStack.RemoveAt($script:MapStack.Count - 1) }; Map-Go $null } ($script:MapStack.Count -gt 1)
  Add-Ctx $m '-'; Add-PathItems $m $n.p
  $script:CtxMenu = $m; $m.Show($script:MapUi.pn, $pt) }
# ---------- themed tables and ball-on-a-line scrollbars ----------
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @"
using System; using System.Drawing; using System.Drawing.Drawing2D; using System.Runtime.InteropServices; using System.Windows.Forms;
public static class OmList {
  // Column headers drawn like the card title strips: dark gradient, a line in the widget's colour, light text
  public static void Style(ListView lv, Color accent, Font font) {
    lv.OwnerDraw = true;
    lv.DrawColumnHeader += (s, e) => {
      var g = e.Graphics; var r = e.Bounds;
      using (var b = new LinearGradientBrush(r, Color.FromArgb(68, 72, 82), Color.FromArgb(46, 48, 54), 90f)) g.FillRectangle(b, r);
      using (var p = new Pen(Color.FromArgb(60, 0, 0, 0))) g.DrawLine(p, r.Right - 1, r.Top + 4, r.Right - 1, r.Bottom - 5);
      using (var p = new Pen(Color.FromArgb(90, 255, 255, 255))) g.DrawLine(p, r.Right, r.Top + 4, r.Right, r.Bottom - 5);
      using (var b = new SolidBrush(Color.FromArgb(200, accent))) g.FillRectangle(b, r.Left, r.Bottom - 2, r.Width, 2);
      var flags = TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix;
      if (e.Header.TextAlign == HorizontalAlignment.Right) flags |= TextFormatFlags.Right; else if (e.Header.TextAlign == HorizontalAlignment.Center) flags |= TextFormatFlags.HorizontalCenter;
      TextRenderer.DrawText(g, e.Header.Text, font, new Rectangle(r.X + 7, r.Y, r.Width - 14, r.Height - 2), Color.FromArgb(232, 232, 236), flags); };
    lv.DrawItem += (s, e) => { e.DrawDefault = true; };
    lv.DrawSubItem += (s, e) => { e.DrawDefault = true; };
    // the last column fills the rest of the header, so no unthemed strip is left at the right
    EventHandler fill = (s, e) => { if (lv.Columns.Count > 0) lv.Columns[lv.Columns.Count - 1].Width = -2; };
    lv.Resize += fill; lv.HandleCreated += fill;
  }
}
public class OmScrollBar : Control {
  [StructLayout(LayoutKind.Sequential)] struct SCROLLINFO { public uint cbSize, fMask; public int nMin, nMax; public uint nPage; public int nPos, nTrackPos; }
  [DllImport("user32.dll")] static extern bool GetScrollInfo(IntPtr h, int bar, ref SCROLLINFO si);
  [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int idx);
  [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, int msg, IntPtr w, IntPtr l);
  const int WS_HSCROLL = 0x100000, WS_VSCROLL = 0x200000, WM_HSCROLL = 0x114, WM_VSCROLL = 0x115, LVM_SCROLL = 0x1014;
  public static int Thick = SystemInformation.VerticalScrollBarWidth;
  public Control Target; public bool Vertical; public Color Accent; Control host; Timer timer, hold;
  int min, max, pos, len; bool dragging, hot; float grab; int holdDir; bool holdPage;
  public OmScrollBar(Control target, bool vertical, Color accent) {
    Target = target; Vertical = vertical; Accent = accent;
    SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
    host = target.Parent; while (host is TableLayoutPanel || host is FlowLayoutPanel) host = host.Parent;
    Visible = false; host.Controls.Add(this); BringToFront();
    timer = new Timer(); timer.Interval = 60; timer.Tick += (s, e) => Sync(); timer.Start();
    hold = new Timer(); hold.Tick += (s, e) => { hold.Interval = 45; Step(holdDir, holdPage); };
  }
  bool Has(int style) { return Target.IsHandleCreated && (GetWindowLong(Target.Handle, -16) & style) != 0; }
  SCROLLINFO Info() { var si = new SCROLLINFO(); si.cbSize = (uint)Marshal.SizeOf(si); si.fMask = 0x17; GetScrollInfo(Target.Handle, Vertical ? 1 : 0, ref si); return si; }
  public void Sync() {
    if (!(Target.Visible && Has(Vertical ? WS_VSCROLL : WS_HSCROLL))) { if (Visible) Visible = false; return; }
    var si = Info(); bool other = Has(Vertical ? WS_HSCROLL : WS_VSCROLL);
    Rectangle cs = host.RectangleToClient(Target.RectangleToScreen(Target.ClientRectangle));
    Rectangle r = Vertical ? new Rectangle(cs.Right, cs.Top, Thick, cs.Height + (other ? Thick : 0)) : new Rectangle(cs.Left, cs.Bottom, cs.Width, Thick);
    if (Bounds != r) Bounds = r;
    int nmax = Math.Max(si.nMin, si.nMax - (int)Math.Max(si.nPage, 1u) + 1), l = Vertical ? cs.Height : cs.Width;
    if (si.nMin != min || nmax != max || (!dragging && si.nPos != pos) || l != len) { min = si.nMin; max = nmax; len = l; if (!dragging) pos = si.nPos; Invalidate(); }
    if (!Visible) { Visible = true; BringToFront(); }
  }
  float A { get { return Thick; } } float R { get { return Thick * 0.32f; } }
  float BallAt(int p) { float span = len - 2 * A - 2 * R; return A + R + (max > min ? (float)(p - min) / (max - min) : 0f) * Math.Max(0, span); }
  protected override void OnPaint(PaintEventArgs e) {
    var g = e.Graphics; g.SmoothingMode = SmoothingMode.AntiAlias; g.Clear(Target.BackColor);
    float c = Thick / 2f, a = A, end = len - A, ball = BallAt(pos), r = R + ((hot || dragging) ? 1.5f : 0);
    Func<float, float, PointF> P = (along, across) => Vertical ? new PointF(across, along) : new PointF(along, across);
    using (var p = new Pen(Color.FromArgb(78, 82, 92), 2f)) g.DrawLine(p, P(a + 2, c), P(end - 2, c));
    using (var p = new Pen(Color.FromArgb(150, Accent), 2f)) g.DrawLine(p, P(a + 2, c), P(ball, c));          // travelled part in colour
    Color arrow = hot ? Accent : Color.FromArgb(185, Accent); float h = Thick * 0.26f;
    using (var b = new SolidBrush(arrow)) {
      g.FillPolygon(b, new[] { P(a * 0.25f, c), P(a * 0.25f + h * 1.3f, c - h), P(a * 0.25f + h * 1.3f, c + h) });
      g.FillPolygon(b, new[] { P(len - a * 0.25f, c), P(len - a * 0.25f - h * 1.3f, c - h), P(len - a * 0.25f - h * 1.3f, c + h) }); }
    PointF bc = P(ball, c);
    if (hot || dragging) using (var b = new SolidBrush(Color.FromArgb(55, Accent))) g.FillEllipse(b, bc.X - r - 3, bc.Y - r - 3, 2 * r + 6, 2 * r + 6);
    using (var path = new GraphicsPath()) { path.AddEllipse(bc.X - r, bc.Y - r, 2 * r, 2 * r);
      using (var pb = new PathGradientBrush(path)) { pb.CenterPoint = new PointF(bc.X - r * 0.35f, bc.Y - r * 0.35f);
        pb.CenterColor = ControlPaint.Light(Accent, 0.6f); pb.SurroundColors = new[] { Accent }; g.FillPath(pb, path); } }
    using (var p = new Pen(Color.FromArgb(90, 0, 0, 0))) g.DrawEllipse(p, bc.X - r, bc.Y - r, 2 * r, 2 * r);
  }
  float Along(MouseEventArgs e) { return Vertical ? e.Y : e.X; }
  void Step(int dir, bool page) { SendMessage(Target.Handle, Vertical ? WM_VSCROLL : WM_HSCROLL, (IntPtr)((page ? 2 : 0) + (dir > 0 ? 1 : 0)), IntPtr.Zero); Sync(); }
  void SetPos(int n) {
    n = Math.Max(min, Math.Min(max, n)); int cur = Info().nPos; if (n == cur) return;
    var lv = Target as ListView; var sc = Target as ScrollableControl;
    if (lv != null) { int unit = Vertical ? (lv.Items.Count > 0 ? lv.GetItemRect(0).Height : 16) : 1; int d = (n - cur) * unit;
      SendMessage(lv.Handle, LVM_SCROLL, (IntPtr)(Vertical ? 0 : d), (IntPtr)(Vertical ? d : 0)); }
    else if (sc != null && sc.AutoScroll) { var o = sc.AutoScrollPosition; sc.AutoScrollPosition = Vertical ? new Point(-o.X, n) : new Point(n, -o.Y); }
    else { int wm = Vertical ? WM_VSCROLL : WM_HSCROLL; SendMessage(Target.Handle, wm, (IntPtr)((n << 16) | 4), IntPtr.Zero); SendMessage(Target.Handle, wm, (IntPtr)8, IntPtr.Zero); }
  }
  protected override void OnMouseDown(MouseEventArgs e) {
    if (e.Button != MouseButtons.Left) return; float t = Along(e), ball = BallAt(pos);
    if (Math.Abs(t - ball) <= R + 4) { dragging = true; grab = t - ball; Capture = true; Invalidate(); return; }
    holdPage = t >= A && t <= len - A; holdDir = (t < (holdPage ? ball : A)) ? -1 : 1; Step(holdDir, holdPage); hold.Interval = 350; hold.Start();
  }
  protected override void OnMouseMove(MouseEventArgs e) {
    float t = Along(e); bool h = Math.Abs(t - BallAt(pos)) <= R + 4 || t < A || t > len - A; if (h != hot) { hot = h; Invalidate(); }
    if (!dragging) return; float span = Math.Max(1, len - 2 * A - 2 * R), f = Math.Max(0, Math.Min(1, (t - grab - A - R) / span));
    int n = min + (int)Math.Round(f * (max - min)); if (n != pos) { pos = n; SetPos(n); Invalidate(); }
  }
  protected override void OnMouseUp(MouseEventArgs e) { hold.Stop(); if (dragging) { dragging = false; Capture = false; Sync(); Invalidate(); } }
  protected override void OnMouseLeave(EventArgs e) { if (hot) { hot = false; Invalidate(); } }
  protected override void OnMouseWheel(MouseEventArgs e) { for (int i = 0; i < 3; i++) Step(e.Delta > 0 ? -1 : 1, false); }
}
"@
function Wc($k) { $c = $script:WidgetColor[$k]; [Drawing.Color]::FromArgb($c[0], $c[1], $c[2]) }
[OmList]::Style($files, (Wc 'files'), $hdrFont); [OmList]::Style($log, (Wc 'log'), $hdrFont); [OmList]::Style($jobs, (Wc 'jobs'), $hdrFont)
$script:Bars = @()
foreach ($t in @(@($files, 'files'), @($tree, 'files'), @($log, 'log'), @($jobs, 'jobs'), @($bk, 'backups'), @($canvas, 'job'))) {
  foreach ($v in $true, $false) { $script:Bars += New-Object OmScrollBar($t[0], $v, (Wc $t[1])) } }
$form.MainMenuStrip = $menu; $form.Controls.Add($menu)

$timer = New-Object Windows.Forms.Timer; $timer.Interval = 1000; $script:Tick = 0
$timer.Add_Tick({ $script:Tick++
  try { Check-Tool; if ($script:Tick % 15 -eq 2) { Check-Alerts }; Update-CloudStats; if ($script:Tick % 5 -eq 0) { $cloudBtn.Invalidate() }; Update-Log; Update-Jobs; if ($script:Tick % 5 -eq 1) { Update-Clock }; Update-Activity; if ($script:Tick % 10 -eq 1) { Update-Drives }; if ($script:Tick % 15 -eq 1) { Update-Backups } } catch { $status.Text = "Update error: $($_.Exception.Message)" } })
$form.Add_Shown({ Start-CloudWatchers; if ($env:BP_PIN) { $script:PinNode = $env:BP_PIN }; Load-Layout; Update-Drives; Update-Jobs; Update-Log; Update-Activity; Update-Backups; $timer.Start(); $anim.Start() })
$form.Add_FormClosing({ if (-not $env:BP_SNAPSHOT -and -not $env:BP_SNAPPRESETS) { Save-Layout } })
if ($env:BP_SNAPPRESETS) {   # test mode: capture the flow map once per preset, then close
  $form.Add_Shown({ Apply-Layout @{} }); $script:SnapList = @($script:Presets.Keys); $script:SnapI = -1
  $pt2 = New-Object Windows.Forms.Timer; $pt2.Interval = 1500
  $pt2.Add_Tick({ $w = $script:Widgets['flow']
    if ($script:SnapI -ge 0) { $bmp = New-Object Drawing.Bitmap($w.Width, $w.Height); $w.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $w.Width, $w.Height))); $bmp.Save("$($env:BP_SNAPPRESETS)-$($script:SnapList[$script:SnapI]).png"); $bmp.Dispose() }
    $script:SnapI++; if ($script:SnapI -ge $script:SnapList.Count) { $pt2.Stop(); $form.Close(); return }; Set-Preset $script:SnapList[$script:SnapI] })
  $form.Add_Shown({ $script:PresetFile = Join-Path $env:TEMP 'om-test-preset.txt'; $pt2.Start() }) }
if ($env:BP_SNAPSHOT) {   # test mode: default layout, save a picture of the window after a few seconds, then close
  $form.Add_Shown({ Apply-Layout @{} })
  if ($env:BP_SNAPACTIONS) { $form.Add_Shown({ Minimize-Widget 'jobs'; Minimize-Widget 'drives'; Close-Widget 'activity'; $fl = $script:Widgets['flow']; $orig = Get-Bounds; $fl.Size = New-Object Drawing.Size(($fl.Width + 300), ($fl.Height + 200)); Resolve-Overlaps $fl $orig }) }
  $snapT = New-Object Windows.Forms.Timer; $snapT.Interval = 9000
  $snapT.Add_Tick({ $snapT.Stop()
    if ($env:BP_SNAPMENU -and -not $script:MenuOpened) { $script:MenuOpened = $true; if ($env:BP_SNAPMENU -eq 'cloud') { Show-CloudMenu } elseif ($env:BP_SNAPMENU -like 'ctx:*') { $k = $env:BP_SNAPMENU.Substring(4); $r = $script:NodeRects[$k]; Show-FlowMenu $k (New-Object Drawing.Point(([int]$r.X + 30), ([int]$r.Y + 30))) }; foreach ($t in $menu.Items) { if ($t.Text -replace '&', '' -eq $env:BP_SNAPMENU) { $t.ShowDropDown() } }; $snapT.Interval = 1500; $snapT.Start(); return }
    $b = $form.Bounds; $bmp = New-Object Drawing.Bitmap($b.Width, $b.Height); $gr = [Drawing.Graphics]::FromImage($bmp); $gr.CopyFromScreen($b.Location, [Drawing.Point]::Empty, $b.Size); $gr.Dispose(); $bmp.Save($env:BP_SNAPSHOT); $bmp.Dispose(); $form.Close() })
  $form.Add_Shown({ $form.TopMost = $true; $form.Activate(); $snapT.Start() }) }
if ($env:BP_TOOLTEST) {   # test mode: BP_TOOLTEST=<output prefix>, BP_TOOLARGS="tool|folder[|folder2]" ; ... runs each tool in turn
  $script:ToolQueue = [Collections.Queue]::new(@($env:BP_TOOLARGS.Split(';'))); $script:ToolTestLeft = $script:ToolQueue.Count
  $tt = New-Object Windows.Forms.Timer; $tt.Interval = 500; $tt.Add_Tick({ if (-not $script:ToolRun -and $script:ToolQueue.Count) { $p = $script:ToolQueue.Dequeue().Split('|')
      if ($p[0] -eq 'health') { Get-DriveHealth } elseif ($p[0] -eq 'fhcheck') { Start-FhCheck ([int]$p[1]) } else { Start-Tool $p[0] $p[0] @($p[1..($p.Count - 1)]) $(switch ($p[0]) { 'dupes' { [long]0 } 'similar' { 8 } default { $null } }) } } }); $form.Add_Shown({ $tt.Start() })
}
if ($env:BP_DRAWTEST) {   # test mode: draw the prospector large at four points of a hop, then exit
  $bmp = New-Object Drawing.Bitmap(800, 260); $g = [Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'; $g.Clear([Drawing.Color]::FromArgb(30, 32, 38))
  $i = 0; foreach ($hp in 0.0, 0.25, 0.5, 0.95) { $x = 110 + 190 * $i; $gy = 225
    Fill-Ell $g ([Drawing.Color]::FromArgb(255, 170, 70)) ($x - 18) ($gy) 36 36
    Draw-Prospector $g $x ([float]($gy - 60 * [math]::Sin([math]::PI * $hp))) 4.5 $(if ($i -eq 3) { -1 } else { 1 }) $hp (0.3 * $i); $i++ }
  $g.Dispose(); $bmp.Save($env:BP_DRAWTEST); $bmp.Dispose(); return }
[void]$form.ShowDialog()









