<#
.SYNOPSIS
    Lightweight screen-region watcher for 7D2D (OSR) numbers.

    Monitors a rectangle in the bottom-right of the primary screen using the
    Windows built-in OCR engine. When a number >= -Threshold appears, it plays
    a "ding". While the number stays on screen, each time it climbs by at least
    -StepUp it dings again.

    Zero external dependencies: uses Windows.Media.Ocr (built into Windows 10/11)
    and System.Drawing / WinForms.

.NOTES
    Run with:  powershell -ExecutionPolicy Bypass -File osr-notifier.ps1
    (or just double-click run-osr-notifier.bat)

    The game must run in *windowed* or *borderless/windowed-fullscreen* mode.
    Exclusive-fullscreen apps can't be screen-grabbed and overlays won't show.

    Press the close button on the small overlay (or Ctrl+C in the console) to stop.
#>

[CmdletBinding()]
param(
    # Number must be at least this to count as "popped up".
    [int]$Threshold = 400,

    # While the number is visible, ding again each time it rises by at least this.
    [int]$StepUp = 400,

    # How often to scan (milliseconds). Lower = more responsive, more CPU.
    [int]$IntervalMs = 600,

    # Watched region. If width/height are 0, a default box is anchored to the
    # bottom-right corner of the primary screen.
    [int]$RegionX = 0,
    [int]$RegionY = 0,
    [int]$RegionWidth = 0,
    [int]$RegionHeight = 0,

    # Upscale factor before OCR (helps with small UI fonts).
    [int]$Scale = 2,

    # Print the raw OCR text in the console for tuning.
    [switch]$ShowOcr
)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Runtime.WindowsRuntime

# --- Initial box position/size -----------------------------------------------
# Priority: explicit -Region* args > last saved position > small default corner.
$primary = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$regionFile = Join-Path $PSScriptRoot 'osr-region.txt'

$haveArgs = ($RegionWidth -gt 0 -and $RegionHeight -gt 0)
if (-not $haveArgs -and (Test-Path $regionFile)) {
    $saved = (Get-Content $regionFile -Raw).Trim() -split ','
    if ($saved.Count -eq 4) {
        $RegionX = [int]$saved[0]; $RegionY = [int]$saved[1]
        $RegionWidth = [int]$saved[2]; $RegionHeight = [int]$saved[3]
    }
}

# 60% smaller than the original 460x240 default.
if ($RegionWidth  -le 0) { $RegionWidth  = 184 }
if ($RegionHeight -le 0) { $RegionHeight = 96 }
if ($RegionX -le 0) { $RegionX = $primary.Right  - $RegionWidth - 20 }
if ($RegionY -le 0) { $RegionY = $primary.Bottom - $RegionHeight - 60 }

# --- WinRT async -> blocking helper (PowerShell 5.1 can't await directly) -----
$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() |
    Where-Object {
        $_.Name -eq 'AsTask' -and
        $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]

function Await($op, [Type]$resultType) {
    $asTask = $asTaskGeneric.MakeGenericMethod($resultType)
    $task = $asTask.Invoke($null, @($op))
    $task.Wait(-1) | Out-Null
    $task.Result
}

# --- OCR engine ---------------------------------------------------------------
[Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Storage.Streams.InMemoryRandomAccessStream, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Storage.Streams.DataWriter, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null

$ocr = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if ($null -eq $ocr) { throw "No OCR language is installed. Add an OCR language pack in Windows Settings > Language." }

# Returns the largest integer found in the box's current on-screen area, or $null.
# Captures wherever the overlay box currently sits (it tracks the box live).
function Read-RegionNumber {
    $r = $form.RectangleToScreen($form.ClientRectangle)
    $w = $r.Width; $h = $r.Height
    if ($w -lt 4 -or $h -lt 4) { return $null }

    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $gfx = [System.Drawing.Graphics]::FromImage($bmp)
    $gfx.CopyFromScreen($r.X, $r.Y, 0, 0, $bmp.Size)
    $gfx.Dispose()

    # Optional upscale for small fonts.
    if ($Scale -gt 1) {
        $bigW = $w * $Scale
        $bigH = $h * $Scale
        $big = New-Object System.Drawing.Bitmap($bigW, $bigH)
        $g2 = [System.Drawing.Graphics]::FromImage($big)
        $g2.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g2.DrawImage($bmp, 0, 0, $big.Width, $big.Height)
        $g2.Dispose()
        $bmp.Dispose()
        $src = $big
    } else {
        $src = $bmp
    }

    $ms = New-Object System.IO.MemoryStream
    $src.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $src.Dispose()
    $bytes = $ms.ToArray()
    $ms.Dispose()

    $ras = New-Object Windows.Storage.Streams.InMemoryRandomAccessStream
    $dw = New-Object Windows.Storage.Streams.DataWriter($ras)
    $dw.WriteBytes($bytes)
    Await ($dw.StoreAsync()) ([uint32]) | Out-Null
    $dw.DetachStream() | Out-Null
    $ras.Seek(0)

    $decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ras)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $sb = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $result = Await ($ocr.RecognizeAsync($sb)) ([Windows.Media.Ocr.OcrResult])
    $sb.Dispose()
    $ras.Dispose()

    $text = $result.Text
    if ($ShowOcr) { Write-Host ("OCR: '{0}'" -f $text) }

    $best = $null
    foreach ($m in [regex]::Matches($text, '\d[\d.,]*')) {
        $clean = $m.Value -replace '[.,]', ''
        $val = 0L
        if ([long]::TryParse($clean, [ref]$val)) {
            if ($null -eq $best -or $val -gt $best) { $best = $val }
        }
    }
    return $best
}

# --- Sounds -------------------------------------------------------------------
function Ding-Appear { [System.Console]::Beep(880, 150) }   # one beep when it appears
function Ding-Up     { [System.Console]::Beep(1320, 150) }  # one (higher) beep when it goes up

# --- Overlay window -----------------------------------------------------------
# SETUP phase : opaque, draggable, resizable. Click LOCK (or press Enter) to begin.
# LOCKED phase: click-through, excluded from capture, monitoring runs.
$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = 'None'
$form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point($RegionX, $RegionY)
$form.Size = New-Object System.Drawing.Size($RegionWidth, $RegionHeight)
$form.MinimumSize = New-Object System.Drawing.Size(40, 24)
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.KeyPreview = $true
$form.BackColor = [System.Drawing.Color]::Magenta
$form.TransparencyKey = [System.Drawing.Color]::Magenta
$form.Opacity = 0.55                                    # see-through while positioning

# Border panel so we can see exactly what is watched.
$border = New-Object System.Windows.Forms.Panel
$border.Dock = 'Fill'
$border.BackColor = [System.Drawing.Color]::FromArgb(30, 30, 30)   # opaque fill in setup
$form.Controls.Add($border)

$paintHandler = {
    param($s, $e)
    $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::Lime, 2)
    $e.Graphics.DrawRectangle($pen, 1, 1, $border.Width - 3, $border.Height - 3)
    $pen.Dispose()
}
$border.add_Paint($paintHandler)

$label = New-Object System.Windows.Forms.Label
$label.AutoSize = $false
$label.Dock = 'Top'
$label.Height = 24
$label.TextAlign = 'MiddleCenter'
$label.BackColor = [System.Drawing.Color]::FromArgb(160, 0, 0, 0)
$label.ForeColor = [System.Drawing.Color]::White
$label.Font = New-Object System.Drawing.Font('Consolas', 8, [System.Drawing.FontStyle]::Bold)
$label.Text = 'drag to move'
$border.Controls.Add($label)

# --- Setup-only chrome: LOCK button + resize grip ----------------------------
$lockBtn = New-Object System.Windows.Forms.Button
$lockBtn.Text = 'LOCK + START'
$lockBtn.Size = New-Object System.Drawing.Size(108, 26)
$lockBtn.BackColor = [System.Drawing.Color]::Lime
$lockBtn.ForeColor = [System.Drawing.Color]::Black
$lockBtn.FlatStyle = 'Flat'
$lockBtn.Font = New-Object System.Drawing.Font('Consolas', 8, [System.Drawing.FontStyle]::Bold)
$border.Controls.Add($lockBtn)

$grip = New-Object System.Windows.Forms.Panel
$grip.Size = New-Object System.Drawing.Size(16, 16)
$grip.BackColor = [System.Drawing.Color]::Lime
$grip.Cursor = [System.Windows.Forms.Cursors]::SizeNWSE
$border.Controls.Add($grip)

function Set-ChromeLayout {
    $bx = [int](($border.Width - $lockBtn.Width) / 2)
    if ($bx -lt 2) { $bx = 2 }
    $by = $border.Height - $lockBtn.Height - 6
    if ($by -lt 26) { $by = 26 }
    $lockBtn.Location = New-Object System.Drawing.Point($bx, $by)
    $grip.Location = New-Object System.Drawing.Point(($border.Width - $grip.Width - 2), ($border.Height - $grip.Height - 2))
}
$border.add_Resize({ Set-ChromeLayout })

# Make the whole overlay click-through so it never blocks the game.
$signature = @'
using System;
using System.Runtime.InteropServices;
public static class ClickThrough {
    [DllImport("user32.dll", SetLastError=true)]
    public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll", SetLastError=true)]
    public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("user32.dll", SetLastError=true)]
    public static extern bool SetWindowDisplayAffinity(IntPtr hWnd, uint dwAffinity);
    public const int GWL_EXSTYLE = -20;
    public const int WS_EX_LAYERED = 0x80000;
    public const int WS_EX_TRANSPARENT = 0x20;
    public const uint WDA_EXCLUDEFROMCAPTURE = 0x11;
    public static void Enable(IntPtr h) {
        int ex = GetWindowLong(h, GWL_EXSTYLE);
        SetWindowLong(h, GWL_EXSTYLE, ex | WS_EX_LAYERED | WS_EX_TRANSPARENT);
        // Keep the overlay visible to the user but invisible to screen capture,
        // so our own border/label never gets OCR'd (no feedback loop).
        SetWindowDisplayAffinity(h, WDA_EXCLUDEFROMCAPTURE);
    }
}
'@
Add-Type -TypeDefinition $signature

# --- Drag to move (setup only) -----------------------------------------------
$script:locked = $false
$script:dragging = $false
$startDrag = {
    if ($script:locked) { return }
    $script:dragging = $true
    $script:dragAnchor = [System.Windows.Forms.Cursor]::Position
    $script:formAnchor = $form.Location
}
$doDrag = {
    if (-not $script:dragging) { return }
    $p = [System.Windows.Forms.Cursor]::Position
    $form.Location = New-Object System.Drawing.Point(
        ($script:formAnchor.X + ($p.X - $script:dragAnchor.X)),
        ($script:formAnchor.Y + ($p.Y - $script:dragAnchor.Y)))
}
$endDrag = { $script:dragging = $false }
$border.add_MouseDown($startDrag); $border.add_MouseMove($doDrag); $border.add_MouseUp($endDrag)
$label.add_MouseDown($startDrag);  $label.add_MouseMove($doDrag);  $label.add_MouseUp($endDrag)

# --- Resize via grip (setup only) --------------------------------------------
$script:sizing = $false
$grip.add_MouseDown({
    if ($script:locked) { return }
    $script:sizing = $true
    $script:sizeAnchor = [System.Windows.Forms.Cursor]::Position
    $script:formSize = $form.Size
})
$grip.add_MouseMove({
    if (-not $script:sizing) { return }
    $p = [System.Windows.Forms.Cursor]::Position
    $nw = [Math]::Max(40, $script:formSize.Width  + ($p.X - $script:sizeAnchor.X))
    $nh = [Math]::Max(24, $script:formSize.Height + ($p.Y - $script:sizeAnchor.Y))
    $form.Size = New-Object System.Drawing.Size([int]$nw, [int]$nh)
})
$grip.add_MouseUp({ $script:sizing = $false })

# --- Lock: persist position, go click-through, start monitoring --------------
$doLock = {
    if ($script:locked) { return }
    $script:locked = $true
    $r = $form.RectangleToScreen($form.ClientRectangle)
    Set-Content -Path $regionFile -Value ('{0},{1},{2},{3}' -f $r.X, $r.Y, $r.Width, $r.Height) -Encoding ASCII
    $lockBtn.Visible = $false
    $grip.Visible = $false
    $border.BackColor = [System.Drawing.Color]::Magenta   # interior now transparent
    $label.TextAlign = 'MiddleLeft'
    $label.Text = ' watching...'
    $form.Opacity = 1
    [ClickThrough]::Enable($form.Handle)                  # click-through + hide from capture
    $timer.Start()
    Write-Host ('Locked. Watching X={0} Y={1} W={2} H={3}' -f $r.X, $r.Y, $r.Width, $r.Height)
}
$lockBtn.add_Click($doLock)
$form.add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Return') { & $doLock } })
$form.add_Shown({ Set-ChromeLayout })

# --- Watch state --------------------------------------------------------------
$script:baseline = 0L     # current tracked value (0 = number is not present)
$script:misses = 0        # consecutive scans with no qualifying number
$script:flash = 0         # ticks remaining to show the "ding" highlight

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = $IntervalMs
$timer.add_Tick({
    try {
        $cur = Read-RegionNumber
    } catch {
        $label.Text = ' OCR error: ' + $_.Exception.Message
        return
    }

    if ($null -eq $cur -or $cur -lt $Threshold) {
        $script:misses++
        if ($script:misses -ge 3) { $script:baseline = 0L }
        if ($null -eq $cur) { $label.Text = ' OSR watch: -' }
        else { $label.Text = (' OSR watch: {0} (below {1})' -f $cur, $Threshold) }
    } else {
        $script:misses = 0
        if ($script:baseline -lt $Threshold) {
            Ding-Appear
            $script:baseline = $cur
            $script:flash = 3
            $label.Text = (' >> appeared: {0}' -f $cur)
        } elseif ($cur -ge $script:baseline + $StepUp) {
            Ding-Up
            $script:baseline = $cur
            $script:flash = 3
            $label.Text = (' ^^ up to: {0}' -f $cur)
        } else {
            if ($cur -lt $script:baseline) { $script:baseline = $cur }
            $label.Text = (' OSR watch: {0}' -f $cur)
        }
    }

    if ($script:flash -gt 0) {
        $script:flash--
        $label.ForeColor = [System.Drawing.Color]::Red
    } else {
        $label.ForeColor = [System.Drawing.Color]::Lime
    }
})

$form.add_FormClosed({ $timer.Stop(); $timer.Dispose() })

# Monitoring starts only when you click LOCK; until then you position the box.
[System.Windows.Forms.Application]::Run($form)
