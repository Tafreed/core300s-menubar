<div align="center">

# Core 300S for macOS

**Your Levoit air purifier's readings, right in the Mac menu bar.**

[![Release](https://img.shields.io/github/v/release/Tafreed/core300s-menubar)](https://github.com/Tafreed/core300s-menubar/releases/latest)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue)
[![MIT license](https://img.shields.io/github/license/Tafreed/core300s-menubar)](LICENSE)

[Install](#install) · [Dashboard](#dashboard) · [Privacy](#your-account-and-data) · [How it works](#how-it-works) · [Build it yourself](#build-it-yourself)

<img src="docs/hero.jpg" alt="The menu bar item showing AQI 44, PM2.5 8 and fan on Auto, with its menu open on the choice of metrics to show" width="900">

<sub>Illustration with simulated readings</sub>

</div>

## What you get

| | |
|---|---|
| 🍃 **At a glance** | AQI, PM2.5, fan and filter life in the menu bar. You choose which ones to show. |
| 📈 **History** | PM2.5 and fan speed over the last hour, 24 hours, 7 days or 30 days. |
| 🔌 **Honest when offline** | The numbers disappear when the purifier isn't connected, so you never see old ones by mistake. |
| 🔒 **Private** | No analytics. Your history stays on your Mac and your password is never saved. |
| 👀 **View only** | It never changes the purifier's settings. |

## Dashboard

Choose **Open Dashboard** in the menu. It follows your Mac's light or dark mode.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/dashboard-dark.png">
  <img src="docs/dashboard-light.png" alt="Dashboard with current PM2.5, fan, filter life and settings, 24-hour average, peak and running time, and a PM2.5 chart" width="900">
</picture>

## Install

You need a Mac with Apple silicon, macOS 14 or later, and a Core 300S already set up in the VeSync app. For an Intel Mac, [build it yourself](#build-it-yourself).

1. Download **Core-300S-arm64.zip** from the [latest release](https://github.com/Tafreed/core300s-menubar/releases/latest) and unzip it.
2. Move **Core 300S** to your Applications folder and open it.
3. macOS blocks it the first time, because it isn't notarized by Apple. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.
4. Click the fan icon in the menu bar, choose **Open Dashboard**, and sign in with your VeSync account.

It opens at login from then on. You can turn that off in its menu.

To remove it, quit it and delete the app and `~/Library/Application Support/Core 300S`.

## Your account and data

- Your password goes only to VeSync, over HTTPS. It is kept in memory while the app runs and never saved.
- VeSync's session token and your history are stored on your Mac, in `~/Library/Application Support/Core 300S`. The token file is readable only by your user account.
- There is no analytics. The app contacts only VeSync, and its local server answers only your own Mac.

## How it works

```mermaid
flowchart LR
  P[Core 300S] -- Wi-Fi --> V[VeSync cloud]
  V -- HTTPS --> S
  subgraph M[Your Mac]
    S[Local server] --> H[(History)]
    S --> B[Menu bar]
    S --> D[Dashboard]
  end
```

The purifier reports to VeSync's cloud over Wi-Fi, and the app reads it from there with [pyvesync](https://github.com/webdjoe/pyvesync). A Swift app draws the menu bar item, and a small Python server inside it talks to VeSync, keeps the history and serves the dashboard at `http://127.0.0.1:8300`.

**How often it updates.** VeSync blocks an account for the day, phone app included, after too many requests. It doesn't publish the limit; other clients use 3,200 a day plus 1,500 per device. By default the app uses half of the 4,700 that gives for one device, which is a reading every 43 seconds. While the menu or dashboard is open it reads every 10 seconds, until 2,800 readings in 24 hours. If several apps use the same VeSync account, they share the limit. The numbers are at the top of [purifier.py](purifier.py).

**AQI** is worked out from the latest PM2.5 reading on the US EPA scale. The official figure uses a 24-hour average.

**History** is recorded only while the app is running and the Mac is awake. PM2.5 is skipped while the purifier is off, because the reading may be out of date.

It has only been tested with a Core 300S. Other Levoit purifiers that pyvesync supports may work.

## Build it yourself

You need Xcode's command line tools (`xcode-select --install`) and [uv](https://docs.astral.sh/uv/).

```bash
./menubar/install.sh        # build and install in Applications
./menubar/build.sh --zip    # build only, and pack a zip for a release
```

To run just the dashboard, without the menu bar app:

```bash
./run.sh          # your purifier
./run.sh --demo   # a simulated one, no account needed
```

Tests use a simulated VeSync cloud, so they need no account either. Run `./run.sh` once first to set up Python.

```bash
.venv/bin/python -m unittest
./menubar/test.sh
```

To publish a new version, push a tag such as `v1.1`. GitHub then tests the code, builds the app and publishes the zip.

## License

[MIT](LICENSE). The downloadable app also contains Python and the packages it uses, under their own licenses, which are included inside the app.

This is an unofficial project, not affiliated with or endorsed by Levoit or VeSync.
