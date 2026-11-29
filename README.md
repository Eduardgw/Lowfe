# Lowfe

A lightweight, private Lo-Fi radio background daemon and KDE Plasma 6 panel widget powered by **MPD** and **MPC**.

## Features

- **Smart Audio Detection:** Automatically fades in Lo-Fi music after a short period of system audio silence and pauses smoothly when other media starts playing or when the screen locks.
- **Private Metadata Sync:** Shares track details (artist, title, progress, volume, and cover art) locally via `~/.config/lofi-radio/status.json` instead of global MPRIS, keeping playback isolated from system media controllers.
- **Low Recurce Usage:** Written in shell and relying solely on local files, it uses very few system resources..

## Requirements

- **MPD** (`mpd`) & **MPC** (`mpc`)
- **PipeWire** with `pipewire-pulse`

## Configuration

### 1. MPD Setup (`~/.config/mpd/mpd.conf`)

Point `music_directory` to your Lo-Fi library and use the `pulse` output (routed via `pipewire-pulse`) to avoid real-time scheduling limits (`RLIMIT_RTTIME`):

```ini
music_directory     "~/Music/Low-FI"
playlist_directory  "~/.config/mpd/playlists"
db_file             "~/.config/mpd/database"
state_file          "~/.local/share/mpd/state"

bind_to_address     "localhost"
port                "6600"

audio_output {
    type    "pulse"
    name    "PipeWire Pulse"
}
