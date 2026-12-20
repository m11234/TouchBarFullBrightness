# TouchBarFullBrightness

Stop MacBook Pro OLED **Touch Bar flickering / white-flashing** on wake from sleep, in dark rooms, and during idle dimming — without touching your main Retina display or requiring `sudo`.

Built and tested on **MacBook Pro 13-inch (M1, 2020 — `MacBookPro17,1`)**.

> **Transparency Note:** I used AI (**Google Antigravity**) to help me build this tool to fix my own flickering MacBook Pro Touch Bar and put it on GitHub to help anyone else dealing with the same issue. The entire program is a single readable Objective-C file ([`src/TouchBarFullBrightness.m`](src/TouchBarFullBrightness.m)) with zero external dependencies that compiles locally on your Mac, so you can easily review every line of code before running it.

---

## Why Does the Touch Bar Flicker?

The Touch Bar is an OLED strip controlled independently from your main screen by macOS's ambient light sensor (`CoreBrightness` + `TouchBarServer`). As the OLED hardware ages, pixels become unstable when driven at **ultra-low voltages (low brightness)**:

1. **Dim rooms & waking from sleep:** Right when waking from sleep (before the ambient light sensor settles) or in dark rooms, macOS drops the Touch Bar down to **~2%–5% brightness (~20 nits)** — right inside the low-voltage flicker threshold.
2. **60-second pre-idle dimming:** After ~60 seconds of keyboard/trackpad inactivity, macOS drops the Touch Bar to **~15% brightness** for 15 seconds before turning it completely off, triggering another round of flashing.

### 5-Second Diagnostic Test (Confirm Before Installing)
Next time your Touch Bar starts flickering, shine your phone's flashlight directly at the **ambient light sensor** (right next to the FaceTime camera at the top of your screen).
- **If the flickering stops immediately** as the Touch Bar brightens up, your Touch Bar has the low-brightness OLED voltage issue and **this tool will fix it**.

---

## Features

- **Forces Full Brightness (`100%` / `~357 nits` by default):** Disables auto-brightness *strictly* for the Touch Bar and holds it at a stable voltage level (with menu bar presets for `100%`, `85%`, `70%`, and `60%`).
- **Main Screen 100% Untouched:** macOS treats your main Retina screen (`Display 1`) and the Touch Bar (`CBDisplayType = 3`) as separate displays. Every write passes a double safety check (`displayID > 1` **and** `CBDisplayType == 3`), so your main display and external monitors keep their normal brightness, F1/F2 keys, True Tone, and auto-brightness.
- **Instant Sleep / Wake Protection:** Hooks the kernel Darwin notification (`com.apple.DFRBrightness.displayStateUpdate`) and `NSWorkspace` wake events with a 3-second high-frequency wake burst so macOS cannot ramp through low brightness when you open the lid.
- **Skips the 15% Pre-Idle Flicker Stage — Still Turns Completely Off When Idle:** Cancels the 15-second ~15% dim transition while still allowing macOS to power the Touch Bar **completely off (`0 nits`)** after ~75 seconds of inactivity or display sleep to prevent OLED burn-in and battery drain.
- **Zero Sleep Battery Drain:** Pauses background checks completely whenever the screen is asleep.
- **Native Menu Bar App + CLI (No `sudo` Required):** Single ~600-line Objective-C file compiled locally with stock macOS Command Line Tools (`clang`), zero external dependencies, and transient runtime changes only (never modifies NVRAM or system files).

---

## Quick Install

Open **Terminal** and run:

```bash
git clone https://github.com/m11234/TouchBarFullBrightness.git
cd TouchBarFullBrightness
./install.sh
```

*(Optional: pass a starting percentage like `./install.sh 85` if you prefer 85% instead of 100%. If prompted to install Apple Command Line Developer Tools, click **Install** and re-run `./install.sh`.)*

---

## Usage

### Menu Bar Controls
Once installed, look for the **sun icon (`☀︎`)** in the top-right macOS menu bar:
- View live Touch Bar brightness (`%`, `nits`, and `Active` / `Idle-Off` state)
- Switch between **100% (Full — Recommended)**, **85%**, **70%**, or **60%**
- Toggle **Skip 15% Pre-Idle Dimming Stage**
- Toggle **Start Automatically at Login**
- **Hide Menu Bar Icon** for an invisible background setup (re-opening `TouchBarFullBrightness.app` in `/Applications` brings the icon back)
- **Restore Auto-Brightness & Quit** anytime

### Command Line Interface (CLI)
You can also inspect or control the Touch Bar directly from Terminal:

```bash
# Show live Touch Bar brightness, physical nits, and state
/Applications/TouchBarFullBrightness.app/Contents/MacOS/TouchBarFullBrightness --status

# Lock Touch Bar brightness to a specific percentage (5–100)
/Applications/TouchBarFullBrightness.app/Contents/MacOS/TouchBarFullBrightness --set 100

# Temporarily hand control back to macOS auto-brightness
/Applications/TouchBarFullBrightness.app/Contents/MacOS/TouchBarFullBrightness --restore
```

---

## Uninstall

To stop the background LaunchAgent, remove the app, and immediately restore default macOS Touch Bar auto-brightness:

```bash
./uninstall.sh
```

Or directly via the installed binary:

```bash
/Applications/TouchBarFullBrightness.app/Contents/MacOS/TouchBarFullBrightness --uninstall-login
rm -rf /Applications/TouchBarFullBrightness.app
```

---

## How It Works Under the Hood

macOS does not expose a public Touch Bar brightness slider, so `TouchBarFullBrightness` dynamically loads Apple's private `CoreBrightness.framework` (`BrightnessSystemClient`) and `DFRBrightness.framework` (`DFRBrightnessClient`) via `dlopen` / `objc_msgSend`:

1. Queries `[DFRBrightnessClient getDFRDisplayID]` and cross-verifies `CBDisplayType == 3`.
2. Sets `DisplayBrightnessAuto = @NO` and `DisplayBrightness = @{ @"Brightness": @(target) }` on the Touch Bar display ID only.
3. Monitors `com.apple.DFRBrightness.displayStateUpdate` and `getDimmingStep` to snap intermediate dimming steps (`step 2`) back to active (`step 1`) with a `0.0s` transition period while leaving full idle power-off (`DFRDisplayState != 2`) intact.

> **Note:** Because this relies on private macOS frameworks, future macOS updates may change internal method signatures, and keeping an OLED strip at higher brightness during active use may slightly increase long-term OLED wear compared to dimmed operation.

---

## License

MIT License — see [LICENSE](LICENSE).
