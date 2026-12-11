# Using Lurker

## Command line

```sh
lurker                      # browse the channels you follow
lurker <channel>...         # watch a channel, with any others' chats as splits
lurker <video or clip link> # e.g. https://twitch.tv/videos/123?t=1h2m
lurker --login              # sign in from the terminal
```

With the Flatpak, use `flatpak run io.github.sp1r17.Lurker` in place of `lurker`.

## Keyboard shortcuts

| Key | Action |
| --- | --- |
| Space | Pause |
| M | Mute |
| Up / Down | Volume |
| Left / Right | Seek 10 seconds, in live streams too |
| [ / ] | Slower / faster (videos) |
| , / . | A frame back / on, paused (videos) |
| Page Up / Page Down | Previous / next chapter |
| Home | Start a resumed video over |
| End | Back to live, after rewinding a stream |
| F | Fullscreen |
| Double-click the video or the top bar | Fullscreen / back |
| C | Show or hide chat |
| O | Chat over the video, or beside it |
| I | Show or hide the stream stats |
| J | Closed captions on or off, where the stream has them |
| U | Sharp on or off, to compare (until the next stream) |
| S | Screenshot of the video, saved in Pictures/Lurker |
| V | Save the last minute of a live stream, in Pictures/Lurker |
| G | Change the layout of several streams |
| R | Refresh (or start a frozen stream again) |
| Enter | Chat in the focused split, or play an offline channel's last broadcast |
| Ctrl+T / Ctrl+W | Open / close a chat split |
| Ctrl+, | Settings, over the stream while watching |
| Ctrl+F | Search the chat, or channels when browsing |
| Ctrl+M | Mentions of you, from every chat |
| Ctrl+C | Copy chat text selected by dragging over it |
| / | Search channels |
| Ctrl+= / Ctrl+- / Ctrl+0, or Ctrl+scroll | Text size |
| Tab / Shift+Tab | Outline the next / previous button, card or setting; then the arrows move it too |
| Enter or Space, outlined | Click what's outlined; Esc hides the outline |
| Menu key or Shift+F10, outlined | The follow and block menu of an outlined card |
| Esc, or the mouse's back button | Back |
| ? | This list, in the app |
| Q | Quit |

On macOS, use Cmd instead of Ctrl, and Option+Left / Right to move by word.

When browsing, the arrow keys outline a card straight away; while watching,
they seek and change the volume until Tab outlines something.

Most of these keys can be changed in Settings → Shortcuts; `?` lists yours
too.

## Several streams at once

While watching a live stream, go back to browsing: it keeps playing in the mini
player. Right-click another live channel and choose "Watch beside" to play it
too, up to four streams in all. This needs the mini player to be on in Settings.

You hear the outlined stream, and the chat and controls are for it. Click
another to switch to it, or the × on it to remove it. The button beside the
quality, or G, changes between a grid and one large stream.

In the mini player, only the stream you hear keeps playing. The others start
again when you go back to it.

## Chat

In chat, Tab completes emote and user names, `:` followed by part of a name opens
the emote picker, `@` lists people to mention (latest to talk first), dragging over messages selects their text, and right-clicking a
message offers to reply to it or copy it.

Click a reply's "Replying to" line for its thread. Highlights and ignored people
can be set in Settings, or with `/highlight` and `/ignore`.

### Search

Ctrl+F's search takes filters with the words: `from:name`, `has:link`,
`has:emote`, `is:mention`, `is:reply`, `is:first`, `is:cheer`, `is:reward`,
`is:announcement`, `is:mine`, `is:deleted`, `is:sub`, `is:mod`, `is:vip`,
`is:streamer` and `badge:name`. A `-` before one leaves those messages out
(`-from:nightbot`).

### Commands

Twitch's chat commands work in the chat box; type `/` and Enter for the full
list. `/w name message` sends a whisper, and
`/poll question | choice | choice` starts a poll.

Commands of your own go in Settings → Chat → Commands, as `/name -> text`:
`{1}` is the first word typed after the name, `{2+}` the second on, `{channel}`
the chat's channel and `{me}` your name. The text can be a command itself, as in
`/tm -> /timeout {1} 10m`.

## Privacy

- **Signing in** is optional, but needed for followed channels, chatting and
  following. It uses Twitch's device code flow: Lurker shows a code to enter at
  twitch.tv/activate, so no password is typed into the app.
- **Channel points:** signed in, watching a live stream earns channel points, as
  on Twitch's site: Lurker tells Twitch each minute you watch (not while paused
  or buffering). Switch it off in Settings.
- **Link previews** are off by default. The page's title and description are
  fetched by Lurker itself, from public addresses only. Its picture shows only
  when it's from Twitch, YouTube, Wikipedia, Imgur or a few other big sites.
  Twitch clips and videos come from Twitch, and YouTube's through its oEmbed.
- **Chat logs** are off by default: a file per channel per day, in Lurker's data
  folder (`chat-logs`), with lines like `[12:34:56] name: message`.
- **Streamer mode** hides whispers (until it's off), link previews, your
  account's name and the sign-in code, and mutes the mention sound: on, off, or
  while OBS is running (not in the Flatpak, which can't see other programs).
- **Updates:** Lurker checks for new versions, and on Windows updates itself.
  Turn the checks off in Settings.

## Notifications

Live notifications show while Lurker is open, on Linux and Windows. Mute
channels, or choose which ones to be notified for, in Settings or by
right-clicking a card. There are none on macOS: they'd need the app signed by
Apple.

## Files

The sign-in and settings are stored in `~/.config/lurker` (`%APPDATA%\lurker` on
Windows).

The logs are `lurker.log` and, from the run before, `lurker.old.log`. Settings →
Bug reports → Copy log copies both. They're in:

- **Linux:** `~/.cache/lurker`
- **Flatpak:** `~/.var/app/io.github.sp1r17.Lurker/cache/lurker`
- **Windows:** `%LOCALAPPDATA%\lurker`
- **macOS:** `~/Library/Caches/lurker`

## Configuration

By default Lurker signs in with the client ID of Twitch's Android TV app, so no
application needs to be registered with Twitch. To use your own, set
`TWITCH_CLIENT_ID` or add it to `config.json` beside the sign-in:

```json
{ "client_id": "your-client-id" }
```

Some features use Twitch's internal GraphQL API, which Twitch can change without
notice: following, followed categories, offline channels, past broadcasts and
chat replay, and your own Twitch emotes in the picker.
