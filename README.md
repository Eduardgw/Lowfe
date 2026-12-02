# <img src="contents/icons/lowfe.svg" alt="" width="50" height="50" align="absmiddle" /> Lowfe

[![KDE Store](https://img.shields.io/badge/KDE%20Store-Lowfe-1d99f3?logo=kde&logoColor=white)](https://store.kde.org/p/2383299/)

An automatic Lo-Fi radio background daemon and KDE Plasma 6 widget powered by **MPD** and **MPC**. It stays hidden while you are listening to something else and quietly fades in your Lo-Fi playlist whenever your system goes silent.

## Features

- **Automatic Playback:** Fades in Lo-Fi music after a few seconds of silence, and fades out smoothly when another app plays audio, an MPRIS player starts, or your screen locks.
- **Dedicated MPD Instance:** Runs its own isolated `mpd` process over a local Unix socket—no need to mess with your system `mpd.conf` or hijack port `6600`.
- **Private & Clean:** Shares track info and cover art locally via `$XDG_RUNTIME_DIR/lowfe/state` instead of global MPRIS, so it doesn't clutter your media keys or system tray.
- **Lightweight & Event-Driven:** Written in pure POSIX shell using `pactl`, `dbus-monitor`, `inotifywait`, and `mpc idle`, using almost zero CPU when idle.
- **Built-in Setup & CLI:** Configure everything straight from the widget settings or control it from the terminal/shortcuts with the `lowfe` CLI.

## Requirements

**Required:**
- `mpd` & `mpc`
- `wireplumber` (`wpctl`)
- `systemd` & `awk`

**Recommended (for instant event detection instead of polling):**
- `libpulse` / `pulseaudio-utils` (`pactl`)
- `dbus` (`dbus-monitor`)
- `inotify-tools` (`inotifywait`)

**Optional:**
- `libnotify` (`notify-send`) & `pipewire` (`pw-play`) for toggle notifications and sound feedback.

## Setup

1. Install **Lowfe** from the [KDE Store](https://store.kde.org/p/2383299/), or install the `.plasmoid` package manually (via **Add Widgets > Get New Widgets > Install From Local File** or `kpackagetool6 -t Plasma/Applet -i lowfe.plasmoid`).
2. Add **Lowfe** to your Plasma panel.
3. Open the widget's **Configure > Service** tab, pick your music folder (defaults to `~/Music/Low-FI`), and click **Enable**.

Lowfe will automatically generate its config, start the `lowfe.service` user unit, index your music folder in the background, and link the `lowfe` command to `~/.local/bin/lowfe`.

## CLI Usage

You can bind `lowfe toggle` to a global keyboard shortcut in KDE or use the CLI directly:

```bash
lowfe toggle      # turn automatic radio on/off
lowfe next        # skip to the next track
lowfe status      # print current service and playback state
lowfe doctor      # check dependencies, service status, and audio outputs
lowfe log         # view recent service logs
```

## Uninstalling

1. Open **Configure > Service** and click **Disable** (or run `lowfe uninstall`) to stop and remove the systemd service and CLI wrapper.
2. Remove the widget from Plasma.
3. *(Optional)* Delete leftover config, database, and icon files:
```bash
rm -rf ~/.config/lowfe ~/.local/state/lowfe ~/.local/share/icons/hicolor/scalable/apps/lowfe.svg
```



## Credits & License

The widget UI, base code and translations are based on [plasmusic-toolbar](https://github.com/ccatterina/plasmusic-toolbar) by Claudio Catterina.

Licensed under **GPL-3.0**.
