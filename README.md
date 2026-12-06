# usb-audio-guard

**Fix macOS USB audio randomly going silent on Mac mini, MacBook, and Apple Silicon Macs—especially behind a KVM switch or USB hub—without unplugging cables or switching speakers back and forth.**

`usb-audio-guard` is a lightweight, native Swift macOS `LaunchAgent` that eliminates `usbaudiod` `bad status 0xe00002e8` (`kIOReturnOverrun`) silent stalls on USB 1.1 / UAC 1.0 headsets, DACs, speakers, and soundbars. No kernel extensions, no virtual audio drivers (no BlackHole/Loopback needed), and no SIP changes.

---

## Is This Your Problem?

`usb-audio-guard` is built for this exact macOS CoreAudio failure pattern:

- **Audio goes completely silent** on your USB headset, USB DAC, or USB speaker while macOS Sound Settings still shows it connected and apps appear to be playing.
- **Switching output to Mac mini Speakers / Built-in Speakers and switching back** to your USB audio device immediately restores sound—until it happens again minutes later.
- **Triggered by normal playback changes**: switching browser tabs or YouTube videos, pausing and resuming, notifications ending, or toggling a **KVM switch** between a Mac and Windows PC.
- **Happens behind a USB 2.0 hub, dock, or KVM switch** where the USB audio device shares a port with a keyboard, mouse, or monitor USB hub.

---

## Quick Diagnostic Check

Confirm whether you are hitting the same macOS `usbaudiod` USB overrun bug by running this read-only command in Terminal:

```bash
/usr/bin/log show --last 6h --predicate 'process == "usbaudiod" AND (eventMessage CONTAINS "0xe00002e8" OR eventMessage CONTAINS "0xe00002f0")' --style compact
```

If you see lines like these right when your audio went silent, `usb-audio-guard` fixes this exact issue:

```text
usbaudiod: (IOUSBHost) Error: Unable to abort IO. with reason: (null)
usbaudiod: [:ioio] [0x1]:Abort pipe failed with error: 0xe00002f0
usbaudiod: [:ioio] [0xc]:bad status 0xe00002e8
```

- `0xe00002f0` = `kIOReturnNotFound` (pipe abort race during rapid `performStopIO` → `performStartIO`)
- `0xe00002e8` = `kIOReturnOverrun` (USB isochronous explicit-feedback data overrun on restart)

---

## Root Cause

1. **USB 1.1 Full-Speed (12 Mbps) / UAC 1.0 Audio Devices + Single-TT Hubs:** Many USB headsets, budget DACs, and speakers operate at USB 1.1 Full-Speed. When connected through a KVM switch or USB 2.0 hub alongside other USB 1.1 devices (keyboard/mouse), they share a single Transaction Translator (Single-TT).
2. **Fast `performStopIO` → `performStartIO` Race:** When browsers (Chrome, Arc, Dia, Safari) or media players stop one stream and start the next within ~10–30 ms, macOS `usbaudiod` tears down and immediately restarts the USB isochronous pipes (`performStopIO` → `performStartIO`), hitting `Abort pipe failed with error: 0xe00002f0` and `bad status 0xe00002e8`.
3. **Silent Desync:** CoreAudio (`coreaudiod`) keeps `HALS_IOEngine2` in the `Running` state and continues sending audio frames, while the USB DAC endpoint outputs silence until `usbaudiod` is forced idle for ~500 ms+ (which is why manually toggling to Built-in Speakers and back temporarily fixes it).

---

## How `usb-audio-guard` Fixes It

`usb-audio-guard` runs as a user `LaunchAgent` with a two-layer defense (protecting **any** connected USB audio output device by default, or a specific device via `--device`):

1. **Layer 1 — Silent CoreAudio Keep-Alive (Prevents the stall):**
   - Watches `kAudioHardwarePropertyDefaultOutputDevice` and `kAudioHardwarePropertyDevices`.
   - Whenever a matching USB audio device is connected and selected as Default Output, attaches a real-time-safe `AudioDeviceIOProcID` writing exact digital silence (`memset` zeros, zero heap allocations or locks in the audio callback).
   - Keeping CoreAudio's IO engine active prevents `usbaudiod` from tearing down and rapidly restarting USB pipes between tracks, tabs, or pauses.
   - Automatically detaches when you switch output to another device (speakers, AirPods, HDMI/DisplayPort), switch your KVM away from the Mac, or sleep the Mac (resuming cleanly on wake/reconnect).

2. **Layer 2 — Real-Time `usbaudiod` Overrun Auto-Recovery (Automatic fallback):**
   - Streams `usbaudiod` logs in real time for `bad status 0xe00002e8`.
   - If an overrun still occurs (for example, right after switching a KVM back to the Mac), it mutes your fallback speaker (preferring Built-in Speakers), switches Default Output away for 750 ms so `usbaudiod` resets its USB pipes cleanly, switches back to your USB audio device, unconditionally restores your fallback speaker's original mute state, and re-engages Layer 1 keep-alive (guarded by a 5 s cooldown and 3-per-30 s circuit breaker).

**Key properties:**
- **No kexts or virtual audio drivers** (unlike BlackHole/Soundflower setups, volume keys and system output routing work natively).
- **KVM-aware & sleep-safe** (detaches cleanly on USB disconnect and `NSWorkspace.willSleepNotification`).
- **Works with any USB audio output** (`kAudioDeviceTransportTypeUSB`) or a single target via `--device`.

---

## Install

**Requirements:** macOS + Xcode Command Line Tools (`xcode-select --install` if `swiftc` is not installed).

Protect any connected USB audio output device (recommended default):

```bash
git clone https://github.com/ilmimris/usb-audio-guard.git
cd usb-audio-guard
./install.sh
```

Or target only a specific device (case-insensitive substring match on device name or UID):

```bash
./install.sh --device "My USB DAC"
```

This compiles `main.swift` to `~/.local/bin/usb-audio-guard` and registers/starts `~/Library/LaunchAgents/com.ilmimris.usb-audio-guard.plist`.

> **One-time macOS Microphone Prompt:** If your USB audio device exposes both audio output and microphone input streams (common on USB headsets and speakerphones), macOS will show a one-time permission prompt (`"usb-audio-guard" would like to access the microphone`) when CoreAudio attaches the keep-alive `IOProc`. Click **Allow** (or **Don't Allow**—the daemon only writes silence to output buffers).

---

## Setup with an AI Agent

Copy and paste this prompt into your coding agent (Antigravity, Claude Code, Codex, Cursor, etc.):

```text
Check if this Mac has the usbaudiod 0xe00002e8 USB audio overrun issue and set up usb-audio-guard as a macOS LaunchAgent:

1. Check recent logs with `/usr/bin/log show --last 6h --predicate 'process == "usbaudiod" AND (eventMessage CONTAINS "0xe00002e8" OR eventMessage CONTAINS "0xe00002f0")' --style compact` and inspect connected audio devices with `system_profiler SPAudioDataType`.
2. Clone https://github.com/ilmimris/usb-audio-guard.git (for example into ~/Proj/usb-audio-guard or ~/.local/src/usb-audio-guard) and run `./install.sh` inside the cloned repo (or `./install.sh --device "<name>"` if I only want to target a specific USB audio device).
3. Watch `~/Library/Logs/usb-audio-guard.log` after starting the LaunchAgent. If macOS pops up a one-time microphone permission dialog (`"usb-audio-guard" would like to access the microphone` — triggered when a USB device has both input and output streams), pause and ask me to click Allow or Don't Allow, and do NOT recompile the binary afterward (recompiling changes its ad-hoc cdhash and re-triggers the prompt).
4. Once running, verify all three checks and report the output:
   - `launchctl print "gui/$(id -u)/com.ilmimris.usb-audio-guard"` shows `state = running`
   - `~/.local/bin/usb-audio-guard --status` shows my USB audio device detected and `running=true` (when selected as Default Output) and fallback speaker `mute=0`
   - `cat ~/Library/Logs/usb-audio-guard.log` confirms both Layer 2 `log stream` monitor started and Layer 1 keep-alive attached.
```

---

## Usage & Diagnostics

- **Check current status:**
  ```bash
  ~/.local/bin/usb-audio-guard --status
  ```
- **Trigger a one-shot silent toggle reset manually:**
  ```bash
  ~/.local/bin/usb-audio-guard --reset-now
  ```
- **Show CLI options:**
  ```bash
  ~/.local/bin/usb-audio-guard --help
  ```
- **View daemon logs:**
  ```bash
  tail -f ~/Library/Logs/usb-audio-guard.log
  ```

---

## FAQ

### Why does switching to Mac mini Speakers and back temporarily fix the silence?
Switching Default Output to Built-in Speakers forces `usbaudiod` to run `performStopIO` and leave your USB audio device idle long enough to clear the stalled isochronous endpoint. Switching back performs a fresh `performStartIO`. `usb-audio-guard` prevents the rapid stop/start race in the first place (Layer 1) and automates that muted toggle in ~750 ms if an overrun ever occurs (Layer 2).

### Which USB audio devices does this work with?
Any USB audio output device recognized by macOS CoreAudio (`kAudioDeviceTransportTypeUSB`)—including USB headsets, USB-C DACs/dongles, desktop speakers, and USB speakerphones—especially USB 1.1 / UAC 1.0 devices behind a KVM switch or USB hub.

### Does it keep my Mac awake?
CoreAudio holds a `PreventUserIdleSystemSleep` assertion while an IO stream is active, just like any app playing audio. However, `usb-audio-guard` listens to `NSWorkspace.willSleepNotification` (manual sleep / lid close) and automatically detaches the keep-alive so sleep works normally, then re-attaches on wake. If you want idle sleep even while plugged in, use `--device` or unload when not at your desk.

### What happens when I switch my KVM to my PC?
When the KVM disconnects the USB audio device from the Mac, `usb-audio-guard` detects `kAudioHardwarePropertyDevices`, immediately detaches the keep-alive, and waits ~500 ms after KVM reconnect before re-attaching so USB enumeration completes cleanly.

### Does it break macOS hardware volume keys or require a virtual audio device?
No. Unlike workarounds that route audio through BlackHole or Soundflower (which disable macOS volume keys on USB devices), `usb-audio-guard` leaves your USB device directly as macOS Default Output.

---

## Uninstall

```bash
./uninstall.sh
```
