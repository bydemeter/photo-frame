<p align="center">
  <img src="docs/icon.png" width="128" alt="Photo Frame icon">
</p>

<h1 align="center">Photo Frame</h1>

<p align="center">
  A quiet digital photo frame that lives on your Mac desktop.<br>
  Your own photos, slowly changing, right where you work. Nothing else.
</p>

<p align="center">
  <img src="docs/hover.png" width="560" alt="Photo Frame on the desktop, with the caption and controls shown on hover">
</p>

## Why

I wanted to see the people and places I love more often, without adding clutter to a minimalist desk.
None of the existing frame apps looked right, so I built one: no Dock icon, no menu bar icon, no windows.
Just a frame on the desktop that behaves like a real one.

## Features

**Photos**
- Show photos from **folders** you choose, or straight from the **Photos app**: your whole library, Favorites, any album, or **On This Day** (photos taken on this date in past years).
- A shuffled playlist with no immediate repeats. New photos are picked up automatically.

**The frame**
- **Reshapes itself to each photo.** Portrait photos get a portrait frame and landscape photos a landscape one, with a smooth, spring-like animation. The photo area stays the same, so the frame never takes over your desktop.
- Frame styles: borderless, white mat, black mat, warm mat. You can fill the frame or show the whole photo.
- A **slow drift** (a gentle Ken Burns effect) keeps photos feeling alive.
- **Dims at night** (in the evening, or with Dark Mode) so it never glares.
- Sits on the desktop under your windows, or above them if you want. It shows on every Space and remembers where you put it.
- **Hidden from screen sharing** and screenshots, so your private photos stay private on calls.

**On hover**
- The place and date ("Lisboa · June 2023"), found from the photo's location. Long place names move onto their own line instead of being cut off.
- Previous, pause and next buttons.
- **Show in Photos** (or Show in Finder) from the right-click menu opens the photo right where it lives, among the shots taken around it, and holds it on the frame while you look. Delete it there and the frame simply moves on.
- ♥ adds the photo to your Favorites (in Photos, or as a Finder tag for folder photos).
- 🗑 deletes a photo you don't want. It is built to be hard to trigger by accident:
  - The button sits apart from the navigation buttons.
  - It ignores clicks for a moment after the controls appear.
  - It always asks first, with a preview of the photo. **Cancel** is the default button.
  - Files go to the Trash, and Photos items go to *Recently Deleted*, so you can always get them back.

<p align="center">
  <img src="docs/portrait.png" height="300" alt="Portrait photo in a black mat frame">
  &nbsp;
  <img src="docs/landscape.png" height="300" alt="Landscape photo in a borderless frame">
</p>

<p align="center">
  <img src="docs/menu.png" width="400" alt="Right-click menu">
  &nbsp;
  <img src="docs/delete.png" width="300" alt="Delete confirmation">
</p>

## Lightweight by design

- A single native Swift / AppKit file (about 1,600 lines) with no dependencies.
- Photos are decoded at the size they're displayed (ImageIO / PhotoKit), so memory stays around **20–30 MB**.
- Uses almost no CPU between transitions. The slideshow pauses while the screen is asleep or the frame is covered, and catches up when it's visible again.

## Install

1. Download **Photo-Frame-1.0.dmg** from [Releases](../../releases/latest) and drag the app to Applications.
2. The first time, right-click the app and choose **Open**. The app is not notarized, so macOS asks once.
3. Right-click the frame, then choose **Photo Source** to pick a folder or your Photos library.

Requires macOS 14 or later. It runs natively on Apple silicon and Intel Macs.

## Build from source

You need the Xcode command line tools (`xcode-select --install`).

```bash
git clone https://github.com/bydemeter/photo-frame.git
cd photo-frame
./build.sh            # builds "Photo Frame.app" and "Photo Frame.dmg"
./build.sh --install  # ...and installs it to /Applications and launches it
```

The app icon is drawn in code ([`makeicon.swift`](makeicon.swift)).

## Using it

| Action | How |
|---|---|
| Move | Drag the frame |
| Resize | Drag any edge or corner — the cursor changes when you're on one (it keeps the photo's shape) |
| Next photo | Double-click, or hover and press › |
| All settings | Right-click the frame |
| Show a folder | Drop it onto the frame |

## Privacy

Everything stays on your Mac. Photo Frame only changes your library when you ♥ or delete a photo yourself.
Place names are looked up with Apple's geocoder, and only for the photo you're hovering over.

## License

[MIT](LICENSE)
