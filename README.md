# usb-audio-guard

A lightweight macOS LaunchAgent written in Swift that fixes silent/missing USB audio output on USB 1.1 / UAC 1.0 headsets, DACs, and speakers connected through USB hubs or KVM switches.

## The Problem

When a USB 1.1 Full-Speed (12 Mbps) audio device sits behind a Single-TT USB 2.0 hub (common in KVM switches alongside a keyboard and mouse), macOS `usbaudiod` can stall silently whenever apps quickly stop and restart audio streams (such as switching browser tabs/videos or pausing and resuming):

```text
usbaudiod: [:ioio] [0x1]:Abort pipe failed with error: 0xe00002f0
usbaudiod: [:ioio] [0xc]:bad status 0xe00002e8   (kIOReturnOverrun)
```

CoreAudio still reports the device as running, so audio keeps playing into silence until you manually switch output to your built-in speakers and back to the USB audio device.

## How `usb-audio-guard` Fixes It

`usb-audio-guard` runs as a user LaunchAgent with a two-layer defense (automatically guarding any connected USB audio output device by default, or a specific one via `--device`):

1. **Layer 1 — Silent Keep-Alive (Prevents the stall):**
   - Watches CoreAudio `kAudioHardwarePropertyDefaultOutputDevice` and `kAudioHardwarePropertyDevices`.
   - Whenever a matching USB audio device is connected and selected as the Default Output, it attaches a real-time-safe `AudioDeviceIOProcID` writing digital silence (`memset` zeros).
   - Keeping CoreAudio's IO engine active prevents `usbaudiod` from tearing down and rapidly restarting the USB isochronous pipes between tracks or app pauses.
   - Automatically detaches when you switch output to another device, toggle your KVM away from the Mac, or put the Mac to sleep (resuming after wake/reconnect).

2. **Layer 2 — Real-Time Overrun Auto-Recovery (Fallback):**
   - Streams `usbaudiod` logs in real time for `bad status 0xe00002e8`.
   - If an overrun still occurs (for instance, right when switching back on a KVM), it mutes the fallback speaker (preferring built-in speakers), switches Default Output to it for 750 ms so `usbaudiod` resets USB pipes cleanly, switches back to the USB audio device, restores the fallback device's original mute state, and re-engages Layer 1 keep-alive (protected by a 5 s cooldown and 3-per-30 s circuit breaker).

## Install

Protect any USB audio output device (default):

```bash
./install.sh
```

Or target only a specific device (substring match on device name or UID):

```bash
./install.sh --device "My USB DAC"
```

This compiles `main.swift` to `~/.local/bin/usb-audio-guard` and registers/starts `~/Library/LaunchAgents/com.ilmimris.usb-audio-guard.plist`.

> **Note:** If your USB audio device exposes both audio output and microphone input streams, macOS will show a one-time permission prompt (`"usb-audio-guard" would like to access the microphone`) when CoreAudio attaches the keep-alive `IOProc`. Click **Allow** (or **Don't Allow**—it only outputs silence).

## Setup with an AI Agent

Copy and paste this prompt into your coding agent (Antigravity, Claude Code, Codex, Cursor, etc.):

```text
Set up and install usb-audio-guard as a macOS LaunchAgent on this Mac:

1. Clone https://github.com/ilmimris/usb-audio-guard.git (for example into ~/Proj/usb-audio-guard or ~/.local/src/usb-audio-guard) and inspect connected audio devices with `system_profiler SPAudioDataType` to see which USB audio output device(s) are present.
2. Run `./install.sh` inside the cloned repo (or `./install.sh --device "<name>"` if I only want to target a specific USB audio device).
3. Watch `~/Library/Logs/usb-audio-guard.log` after starting the LaunchAgent. If macOS pops up a one-time microphone permission dialog (`"usb-audio-guard" would like to access the microphone` — triggered when a USB device has both input and output streams), pause and ask me to click Allow or Don't Allow, and do NOT recompile the binary afterward (recompiling changes its ad-hoc cdhash and re-triggers the prompt).
4. Once running, verify all three checks and report the output:
   - `launchctl print "gui/$(id -u)/com.ilmimris.usb-audio-guard"` shows `state = running`
   - `~/.local/bin/usb-audio-guard --status` shows my USB audio device detected and `running=true` (when selected as Default Output) and fallback speaker `mute=0`
   - `cat ~/Library/Logs/usb-audio-guard.log` confirms both Layer 2 `log stream` monitor started and Layer 1 keep-alive attached.
```

## Usage & Diagnostics

- Check current status:
  ```bash
  ~/.local/bin/usb-audio-guard --status
  ```
- Trigger a one-shot silent toggle reset manually:
  ```bash
  ~/.local/bin/usb-audio-guard --reset-now
  ```
- Show CLI options:
  ```bash
  ~/.local/bin/usb-audio-guard --help
  ```
- View daemon logs:
  ```bash
  tail -f ~/Library/Logs/usb-audio-guard.log
  ```

## Uninstall

```bash
./uninstall.sh
```
