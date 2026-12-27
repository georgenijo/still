# Still

A minimal photo viewer for macOS. Pick a drive or folder and browse its photos in place, including subfolders. No importing, no uploads, and no changes to your files.

![Still showing a sample image with the filmstrip below](docs/screenshot.png)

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
| Double-click or Z | Zoom |
| F | Full screen |
| I | Photo details |
| ⌘O | Open a folder |
| ⌘R | Rescan the folder |
| ⌘J | Show in Finder |

## Test

```sh
zsh test.sh
```

This briefly opens a window and runs against generated sample images. If a drive named `Untitled` is connected, it also checks that its photos decode, without changing them.

## License

[MIT](LICENSE)
