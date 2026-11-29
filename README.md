# Simple Photos for macOS

Lightweight macOS photo viewer modeled after Windows 11 Photos.

## Features

- Open any image to browse all photos in the same folder (`←` / `→` or click the left/right edges)
- Click-and-drag crop (`Shift` for 1:1 square), saved as a new file alongside the original
- Remove background (`⇧⌘K`), saved as a new transparent PNG
- Seamless letterbox background color matched to the image edges (`B`)
- Reverse image search on Yandex (`Y`)
- Click the filename in the top bar to rename, or right-click to set as wallpaper
- Distraction-free fullscreen (`F` or double-click)
- Supports animated GIFs, WebPs, and APNGs

## Build & Install

```bash
./build.sh
open SimplePhotos.app
```

To install into `/Applications`:

```bash
cp -R SimplePhotos.app /Applications/
```

To set Simple Photos as your default image viewer (or restore macOS Preview), use **Simple Photos → Set as Default for All Images** in the menu bar or the Info panel (`I`).

## Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `←` / `→` or `A` / `D` | Previous / Next image in folder |
| `Click Left / Right Edge` | Previous / Next image in folder |
| `Double-Click` / `F` | Toggle fullscreen |
| `B` / `⌘B` | Toggle matched background color |
| `Scroll` / `Pinch` | Zoom in / out at cursor |
| `0` / `1` | Fit to window / Actual size (`1:1`) |
| `[` / `]` or `⌘L` / `⌘R` | Rotate left / right (`90°`) |
| `M` | Flip horizontally |
| `G` | Toggle transparency grid |
| `⇧⌘K` | Remove background |
| `Y` | Reverse image search (Yandex) |
| `I` | Image info & options |
| `T` | Pin window always-on-top |
| `Space` | Play / pause slideshow |
| `⌘C` | Copy image |
| `⇧⌘R` | Reveal in Finder |
| `Delete` / `⌘⌫` | Move to Trash |
| `⌘O` | Open image or folder |
| `Esc` | Exit fullscreen / reset zoom / stop slideshow |
