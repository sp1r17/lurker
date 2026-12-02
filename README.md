<p align="center">
  <img src="assets/install/lurker.svg" width="128" height="128" alt="Lurker logo">
</p>

<h1 align="center">Lurker</h1>

<p align="center">
  A native desktop client for watching Twitch, on Linux, Windows and macOS.<br>
  Streams play through mpv without ads, alongside a Chatterino-style chat, with no browser involved.
</p>

![A live stream with its chat](packaging/screenshots/watch.png)

<p>
  <img src="packaging/screenshots/multistream.png" width="32%" alt="Four live streams at once, one of them large">
  <img src="packaging/screenshots/mini-player.png" width="32%" alt="A stream in the mini player while browsing">
  <img src="packaging/screenshots/video.png" width="32%" alt="A past broadcast with chat replay">
  <img src="packaging/screenshots/videos.png" width="32%" alt="A channel's past broadcasts">
  <img src="packaging/screenshots/categories.png" width="32%" alt="Browsing categories">
</p>

## Features

- **Streams:** exact qualities, low latency, stream stats, up to four streams at
  once, and a mini player while you browse
- **Videos and clips:** chat replay, chapters, playback speed, and resuming where
  you left off
- **Chat:** 7TV, BTTV and FFZ emotes, splits, history, search, highlights and
  custom commands, beside the video or over it
- **Moderation:** buttons on messages, AutoMod's held messages, and Twitch's chat
  commands
- **Twitch account:** following, channel points, drops, predictions, polls and
  whispers, with more than one account
- **Live notifications** when channels you follow go live (Linux and Windows)

## Install

### Linux (x86-64)

```sh
flatpak install --user https://sp1r17.github.io/lurker/lurker.flatpakref
```

`flatpak update` keeps it up to date. If you installed 0.10.0 or older from a
file, run `flatpak uninstall --user io.github.sp1r17.Lurker` first; your settings
and sign-in are kept.

### Windows (x86-64)

Run `lurker-<version>-x86_64-setup.exe` from the [latest release][release].

### macOS 26 or later (Apple silicon)

Open `lurker-<version>-arm64.dmg` from the [latest release][release] and drag
Lurker to Applications. The app isn't signed by Apple, so macOS won't open it the
first time: after trying, click Open Anyway in System Settings → Privacy &
Security.

All three include mpv and streamlink. The Windows and macOS versions are new and
haven't had much testing yet. To build Lurker yourself, see
[BUILDING.md](BUILDING.md).

## Usage

Open Lurker and sign in to see the channels you follow and to chat. You can also
start it from a terminal:

```sh
lurker <channel>
```

With the Flatpak, use `flatpak run io.github.sp1r17.Lurker` in place of `lurker`.

Press `?` for the keyboard shortcuts. [USAGE.md](USAGE.md) lists them too, along
with command-line options, chat search and commands, privacy, and configuration.

## Reporting bugs

[Open an issue][issue] with Lurker's log, from Settings → Bug reports → Copy log.
For security problems, see [SECURITY.md](SECURITY.md). What's planned is in the
[roadmap](ROADMAP.md).

## License

Copyright © 2026 spirit. Lurker is free software under the
[GNU General Public License, version 3](LICENSE) or (at your option) any later
version; versions up to 0.7.0 were released under the MIT License. The packages
also contain mpv, streamlink and other libraries under their own licenses, some
of them GPL. Text is set in
[Noto Sans](https://fonts.google.com/noto/specimen/Noto+Sans), under the
[SIL Open Font License](assets/fonts/noto_sans/OFL.txt). The Upscale video
setting uses NVIDIA Image Scaling, as ported to mpv by
[agyild](https://gist.github.com/agyild/7e8951915b2bf24526a9343d951db214),
under the MIT License (`assets/shaders/NVScaler.glsl` and `NVSharpen.glsl`).

The name "Lurker" and its icon aren't covered by the license. If you share a
changed version, give it a different name and icon, and don't present it as the
official Lurker or as made by its author. Unchanged copies of official releases
can keep both.

Lurker is not affiliated with or endorsed by Twitch.

[release]: https://github.com/sp1r17/lurker/releases/latest
[issue]: https://github.com/sp1r17/lurker/issues/new/choose
