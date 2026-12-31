<div align="center">

# Core 300S for macOS

**Your Levoit air purifier's readings, right in the Mac menu bar.**

[![Release](https://img.shields.io/github/v/release/Tafreed/core300s-menubar)](https://github.com/Tafreed/core300s-menubar/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
[![MIT license](https://img.shields.io/github/license/Tafreed/core300s-menubar)](LICENSE)

[Install](#install) · [Security and privacy](#security-and-privacy) · [Good to know](#good-to-know) · [Build it yourself](#build-it-yourself)

<img src="docs/hero.jpg" alt="The menu bar item showing AQI 44, PM2.5 8 and fan on Auto, with its menu open on the choice of metrics to show" width="900">

<sub>Illustration with simulated readings</sub>

</div>

## What you get

| | |
|---|---|
| 🍃 **At a glance** | AQI, PM2.5, fan and filter life in the menu bar. You choose which ones to show. |
| 📈 **History** | PM2.5 and fan speed over the last hour, 24 hours, 7 days or 30 days. |
| 🔌 **Honest when offline** | The numbers disappear when the purifier isn't connected, so you never see old ones by mistake. |
| 🔒 **Private and sandboxed** | It talks only to VeSync. Your history stays on your Mac and your password is never saved. |
| 🪶 **Light** | A 1.3 MB native app that uses about 15 MB of memory in the menu bar. |
| 👀 **View only** | It never changes the purifier's settings. |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/window-dark.png">
  <img src="docs/window-light.png" alt="The app's window with current air quality, fan, filter life and details, 24-hour totals, and charts of PM2.5 and fan speed" width="860">
</picture>

## Install

You need macOS 14 or later and a Levoit Core 300S already set up in the VeSync app.

1. Download **Core-300S.zip** from the [latest release](https://github.com/Tafreed/core300s-menubar/releases/latest) and open it.
2. Move **Core 300S** to your Applications folder and open it.
3. macOS blocks it the first time, because it isn't notarized by Apple. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.
4. Sign in with your VeSync account.

The app opens at login from then on. You can change that, and what the menu bar shows, in its Settings.

Updating from version 1.0? Replace the old app with the new one. Your history and sign-in come along.

## Security and privacy

- **Sandboxed.** macOS limits the app to the internet and its own private folder. It can't read your files, and nothing can connect to it.
- **Talks only to VeSync,** over HTTPS. It refuses to be redirected to any other server.
- **Your password is never saved.** It is used once, to sign in. After that the app keeps only VeSync's session token, in a file only your user account can read and that Time Machine skips.
- **Your history stays on your Mac.** There are no analytics. You can erase it in Settings.
- **Read-only.** It never sends the purifier a command.
- **No third-party code** is included in the app, and its releases are built by GitHub from the code you see here.

Found a security problem? Please [report it](https://github.com/Tafreed/core300s-menubar/issues) without including anything from your account.

## Good to know

**How often it updates.** Every 43 seconds, or every 10 while you're looking at it. VeSync blocks an account for the day, phone app included, after too many requests. It doesn't publish the limit; other apps use 3,200 a day plus 1,500 per device. By default this app uses half of what one device gets, and live updates pause after 2,800 readings in 24 hours. If several apps use the same VeSync account, they share the limit.

**AQI** is worked out from the latest PM2.5 reading on the US EPA scale. The official figure uses a 24-hour average.

**History** is recorded only while the app is running and the Mac is awake. PM2.5 is skipped while the purifier is off, because the reading may be out of date.

**Other purifiers.** It has only been tested with a Core 300S. The Core 200S, 400S and 600S may work.

## Build it yourself

You need only Xcode's command line tools (`xcode-select --install`).

```bash
./install.sh   # build and install in Applications
./test.sh      # run the tests; no VeSync account needed
```

To publish a new version, change it in `build.sh` and push a tag such as `v2.1`. GitHub then tests the code, builds the app and publishes the zip.

## License

[MIT](LICENSE). VeSync has no public documentation; [pyvesync](https://github.com/webdjoe/pyvesync) made it possible to work out how to talk to it.

This is an unofficial project, not affiliated with or endorsed by Levoit or VeSync.
