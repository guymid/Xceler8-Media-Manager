# Xceler8 Media Manager

A Windows app (Godot 4.7.2) that sorts photos and videos in a source folder by month, finds duplicates, marks files already on a server, and moves everything you want to move to month folders there. By default these are `Album YYYY/MM Mon` for photos and `Video YYYY/MM Mon` for videos. The
names, and what the destination is called in the app, are in Settings.

## Example
[![Example](Example/example.png)](Example/example.png)

## Features
- Files already in the destination are automatically marked for local deletion.
- Files that look similar are grouped and the best one in each group is automatically selected for moving to the destination, and the others are marked for deletion. You can make your own choices before transferring.
- All files in the source are displayed by year and month
- An Overview bar shows what will be done with all the source files

## Needs
- Windows PowerShell 5.1, which is part of Windows
- [ffmpeg](https://ffmpeg.org) on the PATH, or its location set in Settings, for video thumbnails and playing videos
- ImageMagick on the PATH (optional) for camera RAW, TIFF and the best HEIC support

## Layout
- `scripts/library.gd`: scanning, duplicates, deleting and syncing, with no UI
- `scripts/folder_match.gd`: recognises how the folders in a destination are named
- `scripts/thumbnails.gd`: thumbnail cache and picture fingerprints
- `scripts/viewer.gd`, `scripts/video_player.gd`: the nearly full screen photo and video viewer. ffmpeg decodes videos while they play
- `scripts/main.gd`, `media_view.gd`, `overview.gd`, `folder_bars.gd`, `modal.gd`, `busy_mask.gd`, `ui_kit.gd`: the interface
- `helper/`: PowerShell and C# for what GDScript can't do, such as creation dates and verified moves
- `helper/faces.cs`, `helper/faces/`: counts the people looking at the camera, to choose between similar photos. It all runs on this PC.
  `NOTICE.txt` there says where the models come from. Needs the Microsoft Visual C++ runtime, which most PCs already have.

Settings, statistics, thumbnails and sync logs are in `%APPDATA%/Xceler8 Media Manager`.

## Rule: nothing in a destination folder is ever deleted
- Source files are deleted in three places only: `DeleteSource` (after a move) and `Recycle` in `helper/helper.cs`, and `delete_items` in
  `scripts/library.gd` for drives without a Recycle Bin.
  A sync first goes through `Guard` in `helper.cs`, which resolves the source's real
  location and, if that is on a network, recognises destination folders by identity as well as by path.
  Deleting duplicates only compares paths, so it doesn't recognise a destination reached through another drive letter.
- A failed or cancelled copy leaves a working file, emptied if the server still answers, called `.xceler8-<PC>.partial`. The next sync into that folder reuses it.
- The tests fail if deleting or renaming code is added anywhere without being reviewed.

## Tests
Use only a new temporary folder: the tests delete and move files.

    bash tests/make_samples.sh <new folder>
    godot --headless --path . -s tests/run_tests.gd -- <new folder>
