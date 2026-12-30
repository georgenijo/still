# Still

A minimal photo and video viewer for macOS. Pick a drive or folder and browse its photos and videos in place, including subfolders. No importing and no uploads, and your files only change when you ask.

![Still showing a sample image with the filmstrip below](docs/screenshot.png)

## Speed

- Photos show a preview right away, then full resolution. Those over 160 megapixels are shown at reduced size. The ones around the current photo are loaded ahead.
- Slow drives show photos while the rest of the folder is still being read.
- Thumbnails are kept in `~/Library/Caches/local.still.viewer` (trimmed to about 1 GB whenever you open a folder), so folders open faster the next time.

## Picks and rejects

Press P to pick a photo or X to reject it, and Still moves to the next one. Press the same key again, or U, to clear a mark, and ⌘Z to undo. In the grid, marks apply to everything selected.

Use the folder menu or ⌘1 to ⌘4 to show all photos, picks, rejects or unmarked ones. Once you've rejected something, a red **Trash rejects** button appears at the top. It asks first, and can show you the rejects before you decide.

Marks are saved on your Mac in `~/Library/Application Support/local.still.viewer/marks.json`, and nothing is written to your cards or drives. They follow photos you rename or move in Still, but not ones you change in Finder.

## Finishing a card

Choose **Copy keepers to…** from the folder menu, or press ⌘K, to copy your picks, or everything you didn't reject, to a folder. Still can put each day in its own folder. Photos already copied there are skipped, so it's safe to run again after adding more to the card. The originals stay where they are.

**Eject**, in the same menu, lets go of the card and tells you when it can be unplugged.

## Videos

Videos appear among the photos with a play badge. Press Return to play one, Space to pause, and Esc to stop. You can mark, copy, move, rename and trash them like photos, but not edit them. Still plays what macOS can play, such as MP4 and MOV. In slideshows and side by side, videos show as a single frame.

## Slideshow

Press S to fill the screen with a slideshow of the photos you're showing. Space pauses, the arrow keys move, P and X still mark, and Esc ends it. Choose 3, 5 or 10 seconds per photo in the View menu.

## Compare

Press C to see a photo beside the next one, or select up to four in the grid first. Zooming and panning move all of them together, so it's easy to see which is sharpest. Click a photo or use the arrow keys to choose the one that P, X and Delete act on. Return opens it alone, and Esc goes back.

## Similar and blurry photos

Choose **Similar** from the folder menu, or press ⌘5, to see bursts and copies of the same photo grouped together. C compares a whole group. **Reject all but the sharpest** marks the rest as rejects and leaves alone anything you already marked. It never deletes, and ⌘Z undoes it.

**Blurry** (⌘6) shows photos where nothing is in focus. It only catches clear cases, so a slightly soft photo won't be listed.

The first search reads every photo in the folder, which takes a while on a slow drive. Later ones only read new photos. What Still learns about each photo is kept in `~/Library/Caches/local.still.viewer/looks.plist`, and never leaves your Mac.

## Editing

Press E to adjust exposure, contrast, highlights, shadows, warmth and saturation, or to rotate and crop. **Auto** (A while editing) balances the light for you. Straighten is in the crop tool (K). Double-click a slider's name to reset it, and hold \ to see the photo without the adjustments. ⌘Z undoes each change.

The original file never changes. Edits are saved on your Mac in `~/Library/Application Support/local.still.viewer/edits.json`, follow photos you rename or move in Still, and show only in Still. Copying or dragging a photo out gives you the original.

To use an edited photo elsewhere, choose **Export a Copy** (⇧⌘E). It saves a new JPEG, HEIC or PNG at full size with the camera details, and never replaces a file.

⌥⌘C and ⌥⌘V copy the look of one photo to others.

## Files

Rename, move, copy or trash photos from the File menu or by right-clicking. In the grid, select several with Shift, ⌘ or by dragging around them, and drag them out to copy them to Finder or another app.

Delete always means the Trash, never permanent deletion. If a photo can't go to the Trash, Still says so and leaves it alone. Trash, rename and move can be undone with ⌘Z until you quit, as long as the file is still where Still put it.

If a name is taken, moves and copies pick a free one, and renames stop. Moving to another drive writes a complete copy there before removing the original.

Edit files (`.xmp`, `.aae`) and Live Photo videos go along with their photo. Renaming one half of a RAW and JPEG pair renames both, but moving or trashing affects only the photos you select.

## Build

Requires an Apple silicon Mac with macOS 14 or later and Xcode or its command line tools.

```sh
zsh build.sh
open build/Still.app
```

To install it, copy `build/Still.app` to your Applications folder.

On first launch, Still opens a drive named `Untitled` if one is connected. Otherwise, choose a folder with ⌘O. It reopens your last folder and photo after that, and the folder menu lists recent ones.

## Shortcuts

| Key | Action |
|---|---|
| ← → | Previous or next photo |
| Space | Toggle grid |
| Return or double-click | Open the selected photo from the grid |
| Return | Play or pause a video |
| Double-click, pinch or Z | Zoom |
| P, X | Pick or reject, then go to the next photo |
| U | Clear the mark |
| C | Compare side by side |
| S | Slideshow |
| E | Edit |
| K | Crop. Return accepts, Esc cancels |
| [ ] | Rotate left or right |
| \ | Hold to see the photo without adjustments |
| ⌥⌘C, ⌥⌘V | Copy and paste edits |
| ⇧⌘E | Export a copy |
| ⌘1 to ⌘4 | Show all, picks, rejects or unmarked |
| ⌘5, ⌘6 | Find similar or blurry photos |
| Delete | Move to Trash |
| ⌘Z | Undo |
| ⌘E | Rename |
| ⇧⌘M, ⇧⌘C | Move to or copy to a folder |
| ⌘K | Copy keepers to a folder |
| ⌘C | Copy |
| ⌘A | Select all in the grid |
| F | Full screen |
| I | Photo details |
| ⌘F | Find by name or subfolder |
| ⌘O | Open a folder |
| ⌘R | Rescan the folder |
| ⌘J | Show in Finder |

## Test

```sh
zsh test.sh
```

This works only on generated sample images and stays in the background. Set `STILL_TEST_WINDOW=1` to include real clicks and shortcuts, which need a window on screen. `STILL_TEST_HOLD=1` pauses that run on a cropped photo. `STILL_TEST_DIR` runs the checks on another drive, and `STILL_TEST_OTHER` adds moves to a second one.

## License

[MIT](LICENSE)
