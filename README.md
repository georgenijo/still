# Still

A minimal photo viewer for macOS. Pick a drive or folder and browse its photos in place, including subfolders. No importing and no uploads, and your files only change when you ask.

![Still showing a sample image with the filmstrip below](docs/screenshot.png)

## Speed

- Photos show a preview right away, then full resolution. The ones around the current photo are loaded ahead.
- Slow drives show photos while the rest of the folder is still being read.
- Thumbnails are kept in `~/Library/Caches/local.still.viewer` (about 1 GB at most), so folders open faster the next time.

## Files

Rename, move, copy or trash photos from the File menu or by right-clicking. In the grid, select several with Shift, ⌘ or by dragging around them, and drag them out to copy them to Finder or another app.

Delete always means the Trash, never permanent deletion. If a drive has no Trash, Still reports it and leaves the file alone. Trash, rename and move can be undone with ⌘Z until you quit, and nothing is ever overwritten.

## Build

Requires an Apple silicon Mac with macOS 14 or later and Xcode or its command line tools.

```sh
zsh build.sh
open build/Still.app
```

To install it, copy `build/Still.app` to your Applications folder.

On first launch, Still opens a drive named `Untitled` if one is connected. Otherwise, choose a folder with ⌘O. It reopens your last folder after that.

## Shortcuts

| Key | Action |
|---|---|
| ← → | Previous or next photo |
| Space | Toggle grid |
| Return or double-click | Open the selected photo from the grid |
| Double-click, pinch or Z | Zoom |
| Delete | Move to Trash |
| ⌘Z | Undo |
| ⌘E | Rename |
| ⇧⌘M, ⇧⌘C | Move to or copy to a folder |
| ⌘C | Copy |
| ⌘A | Select all in the grid |
| F | Full screen |
| I | Photo details |
| ⌘O | Open a folder |
| ⌘R | Rescan the folder |
| ⌘J | Show in Finder |

## Test

```sh
zsh test.sh
```

This briefly opens a window and works only on generated sample images. Set `STILL_TEST_DIR` to run the same checks on another drive.

## License

[MIT](LICENSE)
