# beat-ytdl

A [beat](https://github.com/bycruz/beat) plugin that downloads audio from YouTube. It uses [`yt`](https://github.com/beat-player/yt) (QuickJS for YouTube's player challenges, libcurl for the transfer) on a worker thread, writes the video's title/artist/album as tags, and adds the file to your beat library.

## Install

Download the bundle for your platform from the [releases](../../releases) page (`beat-ytdl-<platform>.lua`) and put it in beat's plugins folder:

- Linux: `~/.config/beat/plugins/`
- macOS: `~/Library/Application Support/beat/plugins/`
- Windows: `%APPDATA%\beat\plugins\`

You can also use **Install from URL** on beat's Settings → Plugins page with the release asset URL (on Android, where the plugins folder is app-private, that is the way to install it).

Platforms: `linux-x86-64`, `linux-aarch64`, `windows-x86-64`, `windows-aarch64`, `macos-x86-64`, `macos-aarch64`, `android-aarch64`.

## Usage

1. Open **Downloads** in the sidebar.
2. Paste one or more YouTube links (separated by spaces, commas or new lines).
3. Choose **Opus (webm)** or **AAC (m4a)** and press **Download**.
4. The queue shows progress, errors and a Cancel button; finished downloads are added to the library and tagged.

The track's tags are:

- **title** and **artist**: from YouTube's title (`Artist - Title` is split; otherwise the channel is the artist),
- **album**: the subfolder setting (or the channel when it is empty).

Settings → Plugins → **YouTube downloads** sets the subfolder inside your music folder (default `YouTube`) and the default format. Downloads go to `<music folder>/<subfolder>`; yt's solved-player cache lives in `<beat config>/ytdl-cache`.

> Note: beat's library currently reads Ogg Opus and M4A, not WebM/Matroska. **AAC (m4a)** downloads are imported and tagged; **Opus (webm)** downloads complete to disk but are reported as unsupported until beat/treble imports WebM.

## Development

```sh
lde test          # unit tests (pure helpers + worker protocol with a fake downloader)
lde bundle        # build a host bundle
~/Tools/lye check .
```

`beat` is a devDependency only used for types and tests; `lde bundle` does not include it. The download worker loads the bundle itself with `LDE_PRELOAD_ONLY` and runs `yt` in its own Lua state, communicating over threading channels.
