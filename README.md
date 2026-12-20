# beat-ytdl

A [beat](https://github.com/beat-player/beat) plugin that searches YouTube, previews playlists and downloads audio from them into your beat library. It uses [`yt`](https://github.com/beat-player/yt) (QuickJS for YouTube's player challenges, libcurl for the transfer) on worker threads; downloaded tracks carry title, artist, album, album artist, track number and count, date, comment and an embedded square cover, and finished albums can be tagged from MusicBrainz.

## Install

Download the bundle for your platform from the [releases](../../releases) page (`beat-ytdl-<platform>.lua`) and put it in beat's plugins folder:

- Linux: `~/.config/beat/plugins/`
- macOS: `~/Library/Application Support/beat/plugins/`
- Windows: `%APPDATA%\beat\plugins\`

You can also use **Install from URL** on beat's Settings → Plugins page with the release asset URL (on Android, where the plugins folder is app-private, that is the way to install it).

Platforms: `linux-x86-64`, `linux-aarch64`, `windows-x86-64`, `windows-aarch64`, `macos-x86-64`, `macos-aarch64`, `android-aarch64`.

Release bundles are built with `lde bundle --bytecode` to keep their size down. A bytecode bundle contains LuaJIT bytecode and only loads under a beat built with a LuaJIT of the same bytecode format (the release builds for a platform all use the same lde toolchain). If you run a beat built with a different LuaJIT, rebuild the bundle without `--bytecode`:

```sh
lde bundle --outfile beat-ytdl.lua
```

## Usage

Open **Downloads** in the sidebar.

- **Search**: type a query to search YouTube. The **Playlists** tab ranks YouTube Music album playlists and albums of audio uploads ahead of playlists of music videos; **Videos** searches individual videos. **More results** continues the list. Ranked results keep the music-video playlists in the list, further down.
- **Preview**: click a playlist to see its tracks, with a checkbox per track, **Select all** / **Clear selection**, and **Download album**. Tracks are numbered in playlist order. Each row is checked for playability: age-restricted, private and unavailable videos are greyed out, show the reason in place of their duration, cannot be ticked and are left out of the download and the "N of M selected" count.
- **Paste links**: paste one or more YouTube video or playlist links (separated by spaces, commas or new lines) into the field. A video link downloads that video; a playlist link opens its preview.
- **Format**: the dropdown beside the header chooses **AAC (m4a)** or **Opus (.opus)** for new downloads. It opens as a floating menu over the page and closes when you pick an option or press outside it.
- **Download buttons**: a search result or preview whose video or playlist is already in the queue shows **Queued**, **Downloading…** or **Downloaded** in place of its button, so it cannot be queued twice.
- **Failed and skipped tracks**: a track that fails does not stop its album. Failed tracks are tried once more, one at a time, after the rest; an age-restricted track is skipped without a retry. The finished card says "N of M downloaded" and lists up to five failed or skipped tracks, each with its reason ("HTTP 403", "Age-restricted") beside it; a red marker shows a failed track, a grey one a skipped track. When YouTube rate-limits (HTTP 429 or its bot check), downloads drop to one at a time and the track is retried.
- **Queue**: each job shows progress, the current track, Cancel while running, and wrapped errors. Finished, failed and cancelled cards have a close button that removes just that card; **Clear finished** removes all of them. Finished downloads are added to the beat library; finished albums show **Match on MusicBrainz** (when the MusicBrainz plugin is loaded) and **Open album**. Finished, failed and cancelled album cards also offer **Download again** when a track is missing or failed; it skips videos already on disk and downloads only the failed and missing tracks. Duplicate videos are skipped with a count of tracks already in your library.
- **Resume**: each file is downloaded under a hidden temporary name, tagged with all its metadata and cover, and only then renamed to its final name. The queue is saved in `<beat config>/ytdl-cache`; after a crash or restart unfinished jobs remove leftover temporary files, resume automatically, and skip tracks already complete.

The tags written to each file are:

- **title** and **artist**: YouTube Music metadata when the video is marked as a track, otherwise split from the title (`Artist - Title`), with the channel as the artist fallback,
- **album** and **albumArtist**: for playlist tracks the track's music release or playlist album and artist; for a single video its YouTube Music release when present, otherwise the cleaned video title and its artist,
- **track** and **trackCount** for playlist tracks, **date** from the release year or upload date, **comment** with the video URL and first description line,
- **cover**: the thumbnail centre-cropped to a square unless **Keep as is** is chosen.

The playlist's solved-player cache, cover/thumbnail cache, video-id index and saved queue live in `<beat config>/ytdl-cache`. Downloads go to `<music folder>/<subfolder>`; playlists get a folder of their own inside it.

Settings → Plugins → **YouTube downloads** sets:

- **Subfolder** inside your music folder (default `YouTube`),
- **Format**, using the same dropdown as the Downloads page (default `AAC (m4a)`),
- **Thumbnail**: **Crop square** or **Keep as is**,
- **Parallel downloads**: how many tracks download at once across all jobs, 1 to 4 (default 3); albums share this limit with single videos,
- **MusicBrainz**: tag albums after they download; automatically matches and tags finished albums when the MusicBrainz plugin is loaded.

## Development

```sh
lde test                    # unit tests (helpers, ranking, worker protocol with fakes)
lde bundle                  # build a source bundle
lde bundle --bytecode       # build the release bundle
~/Tools/lye check .
```

`beat` is a devDependency only used for types and tests; `lde bundle` does not include it. The download worker loads the bundle itself with `LDE_PRELOAD_ONLY` and runs `yt` in its own Lua state, communicating over threading channels.
