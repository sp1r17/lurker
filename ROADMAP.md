# Roadmap to 1.0

Lurker 0.14.0 covers almost everything people do on Twitch as viewers: browsing,
live streams, past broadcasts and clips, chat with third-party emotes, and basic
moderation. Lurker is for Twitch only. Every feature planned for 1.0 lands
before it, since 1.0 starts with a feature freeze; after that, 1.0 is about being
something people can install from the usual places, set up without reading the
README, and rely on.

## What 1.0 means

- Easy to install and keep updated: the Flatpak updates with `flatpak update`,
  and Windows updates itself from inside the app
- Every setting reachable from one settings screen
- No known crashes, freezes or data loss; the last releases ran for weeks
  without one
- Settings and sign-in files that newer versions keep reading, so updates never
  reset anything
- When Twitch changes something (most likely the GraphQL API), the affected
  feature fails on its own with a clear message instead of breaking the app

## 0.8: Settings (released)

- A settings screen collecting what was spread across the top bar and the
  quality menu
- A version field in the saved files, with migration from older versions

## 0.9: Viewer features (released)

- The stream's exact qualities, and an optional highest quality
- Stream stats, with ping to Twitch and latency to the broadcaster
- Chat delayed to match the stream, and a buffer for low latency
- Sorting, uptime on live cards, a History tab, a chosen start page, and clips
  by period
- Following categories, and per-channel live notifications, from the
  right-click menu
- Chat timestamps, streamer and moderator highlights, hidden bots, and
  alternating backgrounds
- New screenshots

## 0.10: Robustness and macOS (released)

- GraphQL failures handled per feature: what didn't load says why, telling an
  API change apart from Twitch being unreachable
- Copy log and Open log folder in Settings, and issue templates asking for the
  version, platform and log
- A memory leak fixed: the seek bar's preview images
- macOS on Apple silicon, built and tested in CI with a disk image in each
  release. No live notifications there: they need an app signed with an Apple
  Developer ID, which Lurker won't have

## 0.11: Distribution (released)

- A Flatpak repository on GitHub Pages: installing once is enough, and
  `flatpak update` picks up new releases. The release's bundle installs from it
  too
- Tested on X11 and Sway: Lurker now quits when the compositor or X server goes
  away, and window dragging on Wayland survives the mouse reconnecting
- x86-64 only on Linux and Windows for 1.0

## 0.12: Missing viewer features (released)

- Watching earns channel points; the balance shows, and bonuses and finished
  drops are claimed automatically
- Chat: pinned messages and predictions above it, Shared Chat shown by each
  channel's picture, whispers, chat over the video in any window (moved and
  resized with the mouse), more chat options, and 10,000 messages kept
- Playback: a lower quality when the stream keeps buffering, muted parts on the
  seek bar, video enhancement, audio normalization, sound output and Bluetooth
  delay settings, screenshots, and stepping frame by frame
- Notifications for title and category changes, and the keyboard shortcut list
  (`?`)

## 0.13: Chat and browsing (released)

- A mini player while browsing, and a preview of a stream when hovering its card
- Themes: Dark or Black (OLED), with an accent colour; settings over the stream
- Chat, catching up with Chatterino: selecting and copying text, sounds and
  flashes on mentions, a Mentions view, search filters, highlighted people and
  badges, ignored and replaced phrases, nicknames, reward names and announcement
  colors, link previews, custom commands, and chat logs
- Polls above the chat, voting in them, betting on predictions, and GIFs
- Moderation: buttons on each message, AutoMod's held messages, and more of
  Twitch's chat commands
- More than one account, streamer mode, changing keyboard shortcuts, and reruns
  marked on stream cards

## 0.14: Multistream and buffered mode (released)

- Multistream: up to four live streams at once, in a grid or one large with the
  others small, choosing which one is heard
- Rewinding live streams, and saving the last minute to a file
- Catching up after a stall by playing slightly faster, smooth motion on high
  refresh rate screens, and fewer pauses as live streams start

## 0.15: Accessibility (released)

- Keyboard navigation: Tab and the arrow keys outline anything clickable, and
  Enter or Space clicks it
- All text readable against its background (WCAG's 4.5:1), in both themes and
  every accent colour
- Menus and the shortcut list fit the window at any text size
- Window moving, resizing and fullscreen tested on GNOME

## Before 1.0

What twitch.tv shows viewers that Lurker doesn't yet:

- Power-ups in chat: gigantified emotes and message effects
- Cheer emotes in Bits messages, instead of plain text
- Hype Trains, sub and follower goals, and charity drives above the chat
- A channel's About page: its description, panels, schedule and social links

Left over from 0.14:

- More testing on Windows, and taking the "new and hasn't had much testing"
  note out of the README once it's earned
- See working live what couldn't be tested yet: claiming a bonus and a finished
  drop, drop progress from watching, a real Shared Chat session, and sending a
  whisper

## 1.0: Release candidate

- Feature freeze; one or two release candidates with bug fixes only
- Bring the README and the Flatpak's metainfo up to date, with new screenshots
- Release 1.0

## After 1.0

- Try submitting to Flathub
- Intel Macs and older macOS versions
- ARM Linux and Windows
