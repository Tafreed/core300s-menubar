# Core 300S for macOS

A small menu bar app and dashboard for the Levoit Core 300S air purifier.

![The menu bar item on light and dark backgrounds: AQI 82, PM2.5 26, fan on Auto](docs/menubar.png)

- **Menu bar:** AQI, PM2.5, fan and filter life. You choose which ones to show.
- **Dashboard:** live readings, plus PM2.5 and fan speed over the last hour, 24 hours, 7 days or 30 days.
- **View only:** it never changes the purifier's settings.

This is an unofficial project, not affiliated with or endorsed by Levoit or VeSync.

## Install

You need a Mac with Apple silicon, macOS 14 or later, and a Core 300S already set up in the VeSync app. For an Intel Mac, [build it yourself](#build-it-yourself).

1. Download `Core-300S-arm64.zip` from [Releases](../../releases/latest) and unzip it.
2. Move **Core 300S** to your Applications folder.
3. Open it. The app isn't notarized by Apple, so macOS blocks it the first time. Go to System Settings → Privacy & Security, scroll down, and click **Open Anyway**.
4. Click the fan icon in the menu bar, choose **Open Dashboard**, and sign in with your VeSync account.

It opens at login from then on. You can turn that off in its menu.

To remove it, quit it and delete the app and `~/Library/Application Support/Core 300S`.

## Your account and data

- Your password goes only to VeSync, over HTTPS. It is kept in memory while the app runs and never saved.
- VeSync's session token and your history are stored on your Mac, in `~/Library/Application Support/Core 300S`. The token file is readable only by your user account.
- There is no analytics. The app contacts only VeSync, and its local server answers only your own Mac.

## How it works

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

## License

[MIT](LICENSE). The downloadable app also contains Python and the packages it uses, under their own licenses, which are included inside the app.
