<p align="center">
  <img src="docs/icon.png" width="128" alt="BatteryKit icon">
</p>

<h1 align="center">BatteryKit</h1>

<p align="center">
  A free, open-source menu bar app that keeps your MacBook's battery at the charge limit you choose,<br>
  with heat protection and live battery and power stats.
</p>

<p align="center">
  <img src="docs/screenshot.png" width="380" alt="BatteryKit menu bar panel">
</p>

---

## Why

Lithium-ion batteries wear faster when they sit at 100% for long stretches, especially when warm. If your MacBook is plugged in most of the day, holding it at around 80% instead can noticeably slow down capacity loss.

macOS 26.4+ has a built-in Charge Limit (80–100%), but nothing more. BatteryKit gives you any limit from 50% to 100%, heat protection, a one-tap "charge to 100% once", and a detailed look at what your battery and Mac are doing.

## Features

- **Charge limit:** anything from 50% to 100%, set with a slider or one-tap presets.
- **Always on:**
  - A background service enforces the limit from boot, even before you log in, and keeps holding it while the Mac sleeps.
  - There's nothing to set up again after a restart.
- **Simple or Advanced:** switch at the bottom of the panel.
  - **Simple** is just the limiter switch, a few limits to pick from, "charge to 100% once" and three numbers.
  - **Advanced** is everything below.
- **Heat protection:** pauses charging when the battery gets too warm, at a temperature you choose. Works whether or not the charge limit is on.
- **Charge to 100% once:** before a long day away from a charger, then it goes back to your limit automatically.
- **Drain to limit:** if you're above your limit, it runs on battery while plugged in until you're back down.
- **Calibrate:** one tap charges to 100% once so macOS keeps its health and percentage readings accurate.
- **°C or °F**, your choice in Settings.
- **Live stats** (updated every 2 seconds while the panel is open), with clickable history charts:
  - Battery health (the same figure macOS shows as Maximum Capacity), cycle count, temperature, voltage
  - Watts coming in from the charger and watts the Mac is using
  - Which apps are using the most power, with the top 3 at any point in time
- **Four looks:** Dark, Light, Color, and Liquid Glass (real glass panels over your desktop, like Control Center).
- **Built-in updater check and one-click uninstall.**

## Requirements

- A MacBook with **Apple silicon** (M1 or later). Intel Macs aren't supported.
- **macOS 26 (Tahoe) or later**
- Apple's **Command Line Tools**, which the installer offers to install if you don't have them
- An **admin account** (the background service needs it to control charging)

## Install

BatteryKit installs from source, so you can see exactly what you're running.

```bash
git clone https://github.com/preston100/BatteryKit.git
cd BatteryKit
bash install.sh
```

The installer builds the app, installs the background service, puts **BatteryKit** in your Applications folder and menu bar, and asks for your password once.

The first time you open the panel, a short setup screen walks you through the rest. The one important step is:

> **System Settings › Battery › ⓘ next to Charging:** turn **Optimized Battery Charging** off and set **Charge Limit** to **100%**.
> Otherwise macOS and BatteryKit fight over charging.

## Update

BatteryKit checks GitHub for a new release when it starts and every few hours. When there is one, an **Update** button appears in the panel (and in Settings). It opens Terminal, downloads that release, runs its installer and asks for your password. Your settings and history are kept.

You can also update by hand:

```bash
cd BatteryKit
git pull
bash install.sh
```

## Uninstall

Use **Settings › Uninstall BatteryKit** in the app, or run:

```bash
bash uninstall.sh
```

Both remove everything and hand charging back to macOS.

## How it works

BatteryKit has two parts:

| Part | Runs as | Does |
|---|---|---|
| `batterykitd` | root, via a LaunchDaemon | Talks to the Mac's System Management Controller (SMC) to stop and start charging, every 10 seconds and on every plug/unplug, sleep and wake |
| `BatteryKit.app` | you, in the menu bar | Shows stats and saves your settings to `/Library/Application Support/BatteryKit/config.json` (only admin accounts can change it) |

On startup the service checks which charge controls your Mac's firmware still allows, and uses the best one:

1. **Charge inhibit** (`CHTE`, or `CH0B`/`CH0C` on older firmware): stops charging while the Mac keeps running on charger power. Silent: no dimming, no charging sound.
2. **Firmware charge limit** (`CHLS`): the firmware's own limit, the mechanism behind Apple's Charge Limit. Also silent. BatteryKit checks that it really holds your limit; if macOS resets it or charging runs past it, BatteryKit drops it and uses the next method. The value that was there before is put back when the limiter is off, the service stops, or you uninstall.
3. **Adapter cutoff** (`CHIE`): where Apple has removed or locked everything above, BatteryKit disconnects the charger in software at the limit, lets the battery "sail" down a few percent, then reconnects. The gap is adjustable in Settings.

> **About adapter cutoff:** in this mode your Mac really is on battery while it sails, so macOS behaves as if you unplugged it: the screen may dim, the charging sound plays when it reconnects, and the battery goes through small charge cycles. The panel tells you when your Mac is in this mode. If you'd rather have a silent hold and 80–100% is enough, Apple's own Charge Limit in System Settings does that; turn BatteryKit's limiter off and keep it for the stats.

If your macOS blocks every method, BatteryKit says so and still works as a battery and power monitor.

**Safety:**
- Charging goes back to normal when the service is stopped or uninstalled. If the service ever crashes, macOS restarts it within seconds.
- While the Mac is awake, BatteryKit never lets the battery run below 10% by itself.
- Before sleep, it reconnects the charger if the battery is at 30% or below. Nothing can run while the Mac is asleep, so the battery is next checked when it wakes.
- A limit of 100% means no limiting at all.
- On adapter-cutoff Macs, pausing for heat means running on battery, so it stops 20 points below your limit (never lower than 20%) and charges again even if the battery is still warm.

The charging rules live in one file, `Shared/Policy.swift`, with unit tests: `bash Tests/run.sh`.

**Per-app power** is an estimate. macOS doesn't measure power per app, so BatteryKit splits the Mac's measured power draw using each app's Energy Impact score. Rankings are reliable; exact watts are approximate.

## Command line

```bash
batterykitd status        # what the service is doing right now
sudo batterykitd probe    # which charge controls your Mac allows
sudo batterykitd release  # hand charging back to macOS immediately
```

Logs: `/Library/Logs/BatteryKit.log`

## Known limitations

- When the Mac is fully **shut down** and plugged in, it charges to 100%, because nothing can run to stop it. This is the same for every app of this kind.
- After plugging in, macOS sometimes waits a minute or two before it starts charging. That's macOS, not BatteryKit.
- Low-wattage chargers (for example a 20 W phone charger) may not supply enough power to charge while the Mac is busy.
- Apple can change the SMC keys in any macOS update. If an update breaks charge control, BatteryKit falls back to monitoring and tells you.
- BatteryKit uses undocumented macOS interfaces, so it can't be distributed through the Mac App Store.

## Privacy

- BatteryKit sends nothing about you or your Mac anywhere. Its only network requests are to GitHub: a check for a newer release (at start, every few hours, and when you open Settings), and the download when you press Update.
- Battery readings and the names of the apps using the most power are saved for 7 days in `/Library/Application Support/BatteryKit/` so the history charts work. Those files stay on your Mac, and other user accounts on the same Mac can read them.

## Disclaimer

BatteryKit controls your Mac's charging hardware through undocumented interfaces. It has been built and tested on a MacBook Air (M4) running macOS 27. It comes with no warranty of any kind, and you use it at your own risk; see the [license](LICENSE).

BatteryKit is an independent project. It is not affiliated with, endorsed by or sponsored by Apple Inc. Apple, Mac, MacBook, MacBook Air and macOS are trademarks of Apple Inc. "Liquid Glass" is Apple's name for its design language.

## License

[MIT](LICENSE) © 2026 Preston Andersen
