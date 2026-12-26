# Copy Speed

A small macOS window that shows how fast Finder is copying: current and average speed, progress and time left.

<img src="screenshot.png" width="360" alt="Copy Speed showing a copy to a USB drive at 109 MB/s, 29% done, about 5 minutes left">

Finder shows how much has been copied, but not the speed. Copy Speed reads the progress Finder already publishes and works out the speed from it. It never touches your files or the copy itself.

## Install

Needs macOS 14 or later and Xcode or the Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/gnclVZ1/copy-speed.git
cd copy-speed
./build.sh
mv "build/Copy Speed.app" /Applications/
```

## Use

Open Copy Speed and copy something in Finder. Closing the window quits the app without stopping the copy.

The window stays on top of the others. To turn that off, untick **Keep on top** in its title bar or press ⌘T.

Drag the edges to resize the window. The graph grows with it, and in a short window it gives way to a compact view. The size is kept for next time.

To open it from Finder, hold ⌘ and drag the app from Applications to the toolbar of a Finder window.

To get the numbers in the terminal instead:

```bash
"/Applications/Copy Speed.app/Contents/MacOS/CopySpeed" --log
```

## How it works

- **Copies:** Finder publishes each copy as an `NSProgress` on the destination folder. The app subscribes to external drives, the usual home folders and any folder where something changes.
- **Drives:** the read and write speed at the bottom comes from the disk's own byte counters in IOKit.
- The large number is the speed over the last 4 seconds, and the time left uses the last minute.
- The average covers the time since the app first saw the copy, so open it before a copy starts to get the average for all of it.

## Limits

- Copies made by tools that don't publish their progress, such as `cp` or `rsync`, only show up as drive activity.
- The drive list only includes external drives connected to the Mac, not network ones.
