# Ledge: a Dynamic Island for the MacBook notch

Move your mouse up to the camera notch and the full panel opens, with four tabs: **Today**, **Week**, **Focus** and **Shelf**. The song pill at the top right opens **Music**.

If you'd rather see a small card first (your timer, the song, or your next task) and click for the rest, turn on **Show a small card on hover first** in the **…** menu.

What's inside:

- **Focus timer.** Pick 15, 25 or 50 minutes and start, or hover a task and press ▶ to focus on it. The ring counts down, and you can pause it or press Done to tick off the task. When time is up you hear a chime and the notch opens for a few seconds.
- **Week.** Today and the next six days side by side. Click a day, then type to add a task to it. Double-click a task to tick it off, or right-click to move it to another day.
- **Focus stats.** Minutes focused today, sessions, your streak of days in a row, and a bar for each of the last seven days.
- **Today's tasks.** Type in "Add a task". "Gym friday 18:00" or "Dentist tomorrow" lands on that day. Put a time at the end and it's sorted by time: "Gym 17:30", "Call mom at 4pm". Click the circle to tick a task off. Press **⌥ Space** anywhere to jump straight to the task box.
- **Music controls** for Apple Music, Spotify and SoundCloud (in Safari, Chrome, Arc, Brave or Edge): artwork, song, a progress bar you can drag to skip around, and back / play-pause / next.
- **A file shelf.** Drag files onto the notch and they wait there. Drag them back out into any app, double-click to open, or right-click to show in Finder or remove. Ledge keeps only where the file is. It never copies or moves it.
- **AirDrop.** Drop a file on the AirDrop tile, or click the tile to send everything on the shelf.

While a focus timer runs or a song plays, the closed notch grows a little on each side of the camera: the timer ring and minutes left, or the artwork and moving bars.

Tasks and the timer are saved in `~/Library/Application Support/Ledge/day.json`.

On a Mac without a notch, or on an external display, Ledge draws a small notch in the middle of the menu bar.

## Install

Needs a Mac on macOS 14 or newer. It works best on a MacBook with a notch.

1. Download **Ledge.zip** from the [latest release](https://github.com/vitjapavlin75-gif/ledge/releases/latest) and unzip it.
2. Drag **Ledge.app** into your Applications folder.
3. The first time, **right-click Ledge.app → Open**, then click **Open**. The app isn't signed with an Apple developer ID, so a plain double-click is blocked the first time. If macOS still refuses, run `xattr -dr com.apple.quarantine /Applications/Ledge.app` in Terminal.

To start it with your Mac, open the **…** menu in the notch and turn on **Open at login**.

## Build it yourself

```bash
./build.sh && open build/Ledge.app
```

This builds `build/Ledge.app` for Apple Silicon and Intel Macs, plus `build/Ledge.zip` to share.

The first time it reads Music or Spotify, macOS asks whether Ledge may control that app. Click **OK**. SoundCloud is only checked after you pick it from the app menu at the top left of the panel, and then macOS asks the same about your browser.

The **…** button at the top right has **Open at login**, clearing finished tasks or the shelf, and **Quit Ledge**. Press **Esc** to close the notch.

## How it works

`Sources/` is Swift (AppKit + SwiftUI) with no dependencies.

- The window sits over the notch and lets clicks pass through until your cursor reaches the notch.
- Music and Spotify announce every play, pause and skip, so Ledge listens for that. It asks the apps over AppleScript for the playback position and artwork, and sends them play/skip that way too.
- For SoundCloud, Ledge reads the song from the browser tab's title and sends play/skip through macOS's Now Playing controls.

To keep the panel open while you work on the layout, start it with `open build/Ledge.app --args -pinStage full -pinTab Today` (or `-pinStage peek`).
