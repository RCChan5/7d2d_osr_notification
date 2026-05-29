# OSR Notifier — Zombie-Kill Audio Alerts for 7 Days to Die

A lightweight, **zero-dependency** desktop overlay for Windows that **tells you, by ear, every time you kill a zombie in *7 Days to Die***. It watches the on-screen score/reward number (the "OSR" value), reads it with the operating system's built-in OCR engine, and plays a beep the moment that number appears or jumps up — so you get instant audio feedback on a kill without taking your eyes off the action.

Because it works purely by reading a number off the screen, the same tool generalizes to **any number that appears anywhere on screen** — a kill counter, a score, a download progress value, a live dashboard metric, and so on.

> **Tech stack:** Windows PowerShell · WinRT (`Windows.Media.Ocr`) · WinForms · GDI+ · a small inline C#/P-Invoke shim. No Python, no Node, no Tesseract, no installs.

---

## Table of Contents

- [Why this exists](#why-this-exists)
- [Demo / How it looks](#demo--how-it-looks)
- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [Usage](#usage)
- [Configuration](#configuration)
- [How it works](#how-it-works)
- [Engineering highlights](#engineering-highlights)
- [Project structure](#project-structure)
- [Troubleshooting](#troubleshooting)
- [Limitations](#limitations)
- [Roadmap](#roadmap)
- [License](#license)

---

## Why this exists

In *7 Days to Die*, killing a zombie awards a score/reward value (the "OSR" number) that flashes up in the corner of the screen. During frantic fights it's easy to miss whether a hit actually finished a zombie off — and the game offers no audio cue, no log, and no API to hook into.

This tool solves that by giving you a **sound on every kill**: it watches the spot where that number appears and beeps the instant it shows up or climbs, so you can confirm kills by ear and keep your focus on the fight. The design goals were that it must:

- give **instant, reliable audio feedback** on a kill,
- require **nothing to install** on a fresh Windows machine,
- never interfere with the game (mouse clicks pass straight through the overlay),
- and be small enough to read and audit in a single file.

The result is a ~360-line PowerShell script that drives Windows' own OCR engine — the same one behind features like "Text Extractor" — directly, with no third-party OCR binaries.

## Demo / How it looks

![The watcher overlay being positioned over an on-screen number](docs/demo.png)

*The calibration overlay (drag to move, drag the corner to resize, then **LOCK + START**) positioned over an example HUD number. Once locked, the box turns click-through and invisible to capture, and begins listening.*

In use:

1. Launch the tool. A small translucent green box appears.
2. **Drag** it over the number you want to watch and **drag the corner** to resize it.
3. Click **LOCK + START** (or press **Enter**).
4. The box becomes click-through and starts listening. You hear:
   - **one beep** the moment a qualifying number appears, and
   - **one (higher) beep** each time it climbs by your configured step.

## Features

- **Kill alert** — beeps when the reward number `≥ Threshold` (default `400`) appears, i.e. when a zombie goes down.
- **Streak / combo alert** — beeps again each time the number jumps by at least `StepUp` (default `400`), catching back-to-back kills; gradual climbs accumulate until the step is reached.
- **Drag-to-position, drag-to-resize** setup phase — line the box up over the reward number with no manual pixel-coordinate guessing.
- **Click-through overlay** — the box never blocks mouse input to the app underneath.
- **Excluded from screen capture** — the overlay is invisible to its own screenshots, so it can never read its own text (no feedback loop).
- **Position memory** — your locked box location/size is saved and restored on the next launch.
- **Self-calibrating display** — the live value is shown in the overlay and flashes on each alert; `-ShowOcr` prints raw OCR text for tuning.
- **Single self-contained file**, no external dependencies, no admin rights required.

## Requirements

| Requirement | Notes |
|---|---|
| Windows 10 (2004+) or Windows 11 | Needs `Windows.Media.Ocr` and `WDA_EXCLUDEFROMCAPTURE`. |
| Windows PowerShell 5.1 | Ships with Windows. (PowerShell 7 also works.) |
| An installed OCR language | English is present by default; otherwise add one under *Settings → Time & language → Language → Optional features*. |
| Target app in **windowed** or **borderless / windowed-fullscreen** mode | Exclusive-fullscreen apps cannot be screen-grabbed and overlays won't draw over them. |

No internet connection is required at runtime.

## Installation

```powershell
git clone https://github.com/RCChan5/7d2d_osr_notification.git
cd 7d2d_osr_notification
```

There is nothing to build or install.

## Usage

**Easiest:** double-click `run-osr-notifier.bat`.

**From a terminal:**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\osr-notifier.ps1
```

Then:

1. Drag the green box over the number; resize it to hug just that number (a tight box = faster and far fewer misreads).
2. Click **LOCK + START** / press **Enter**.
3. Leave it running. Close the overlay (or press `Ctrl+C` in the console) to stop.

To re-tune the OCR live, run with `-ShowOcr` and watch the console print exactly what it reads.

## Configuration

All options are passed as parameters to `osr-notifier.ps1`:

| Parameter | Default | Description |
|---|---|---|
| `-Threshold` | `400` | Minimum value for a number to count as "appeared". |
| `-StepUp` | `400` | Beep again when the number rises by at least this much. |
| `-IntervalMs` | `600` | Scan interval in milliseconds. Lower = more responsive, more CPU. |
| `-Scale` | `2` | Upscale factor applied before OCR; improves reading of small fonts. |
| `-RegionX` / `-RegionY` | auto | Optional explicit top-left start position (pixels). |
| `-RegionWidth` / `-RegionHeight` | auto | Optional explicit start size (pixels). |
| `-ShowOcr` | off | Print the raw recognized text to the console for tuning. |

Example — a tight box, faster polling, alert only on big jumps:

```powershell
.\osr-notifier.ps1 -Threshold 1000 -StepUp 500 -IntervalMs 400 -ShowOcr
```

If no region is given, the tool uses your last locked position (`osr-region.txt`), or falls back to a small box in the bottom-right corner.

## How it works

Each scan cycle runs on a WinForms timer:

1. **Locate** the overlay box's current rectangle on screen.
2. **Capture** exactly that rectangle to a bitmap via GDI+ `Graphics.CopyFromScreen`.
3. **Upscale** the bitmap (default 2×, bicubic) so small UI fonts OCR cleanly.
4. **Recognize** the text with the Windows `OcrEngine`.
5. **Parse** every digit group out of the result, strip thousands separators, and take the largest number found.
6. **Decide and alert:**
   - baseline was below threshold and a number `≥ Threshold` is now present → **appearance** beep;
   - number is now `≥ baseline + StepUp` → **increase** beep;
   - otherwise just track the value (following it downward so a later rise is measured from the low point).
7. After three consecutive empty reads, the baseline resets so a fresh appearance will alert again.

## Engineering highlights

These are the parts that were non-trivial and are worth a look in [`osr-notifier.ps1`](osr-notifier.ps1):

- **Calling async WinRT APIs from PowerShell.** `Windows.Media.Ocr` exposes `IAsyncOperation<T>` methods that PowerShell 5.1 cannot `await`. The script reflects over `WindowsRuntimeSystemExtensions.AsTask`, builds the correct generic `AsTask` at runtime, and blocks on the resulting .NET `Task` — a clean bridge between the WinRT and .NET async worlds with no external libraries.
- **In-memory image hand-off.** The GDI+ bitmap is encoded to PNG in a `MemoryStream`, copied into a WinRT `InMemoryRandomAccessStream` via `DataWriter`, then decoded into a `SoftwareBitmap` for the OCR engine — converting between two image stacks without touching disk.
- **A true click-through overlay.** A small inline C# type (compiled at runtime with `Add-Type`) P-Invokes `SetWindowLong` to add the `WS_EX_LAYERED | WS_EX_TRANSPARENT` extended styles, letting mouse input pass through to the app underneath.
- **Defeating the OCR feedback loop.** Because the overlay sits on top of the region it photographs, it would naively read *its own* border and labels. `SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)` makes the window fully visible to the user yet invisible to screen capture — eliminating the loop without flicker.
- **Robustness details:** the alert baseline follows the number downward; a miss-counter debounces transient OCR dropouts; bitmaps are disposed every cycle to keep memory flat during long sessions.

## Project structure

```
.
├── osr-notifier.ps1      # The application (overlay, capture, OCR, alert logic)
├── run-osr-notifier.bat  # Convenience launcher with example flags
├── osr-region.txt        # Auto-generated: last locked box position (X,Y,W,H)
└── README.md
```

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| No overlay appears over the game | The game is in exclusive fullscreen. Switch it to windowed or borderless. |
| Random/wrong numbers trigger beeps | The box is also catching a clock, FPS counter, or other digits. Resize it tighter around the target number; run with `-ShowOcr` to see what's read. |
| "No OCR language is installed" | Add an OCR language pack in *Settings → Language → Optional features*. |
| Nothing is ever read | Make sure the box is actually over the number after locking; increase `-Scale`; widen the box slightly. |
| Beeps are too frequent / not frequent enough | Tune `-Threshold` and `-StepUp`. |

## Limitations

- **Windows-only** by design — it relies on Windows-specific OCR and windowing APIs.
- Cannot read from **exclusive-fullscreen** applications (a fundamental OS capture limitation).
- OCR accuracy depends on font size and contrast; a tight, well-cropped region matters.
- Tracks integers (commas/periods are treated as thousands separators).

## Roadmap

Ideas for future iterations:

- Optional timestamped CSV log of every alert.
- Custom `.wav` alerts instead of console beeps.
- A global hotkey to pause / re-calibrate without restarting.
- Multiple watched regions in one session.
- A packaged `.exe` (via PS2EXE) for one-click distribution.

## License

Released under the [MIT License](LICENSE). Use it freely.

---

*Built as a focused exercise in driving native Windows APIs (OCR, layered windows, screen-capture exclusion) from a single, dependency-free script.*
