# kiip-audio-guard

A lightweight macOS LaunchAgent written in Swift that fixes silent/missing USB audio output on **KiiP M9** (and similar USB 1.1 Full-Speed audio devices) connected through a USB 2.0 KVM switch.

## The Problem

When a USB 1.1 Full-Speed (12 Mbps) audio device like **KiiP M9** (`0x0bda:0x4809`) sits behind a Single-TT USB 2.0 hub (common in KVM switches alongside a keyboard/mouse), macOS `usbaudiod` can stall silently when apps quickly stop and restart audio streams (for example, switching browser tabs/videos or pausing and resuming):

```text
usbaudiod: [:ioio] [0x1]:Abort pipe failed with error: 0xe00002f0
usbaudiod: [:ioio] [0xc]:bad status 0xe00002e8   (kIOReturnOverrun)
```

CoreAudio still reports the device as running, so audio keeps playing into silence until you manually switch output to Mac mini Speakers and back to KiiP M9.

## How `kiip-audio-guard` Fixes It

`kiip-audio-guard` runs as a user LaunchAgent with a two-layer defense:

1. **Layer 1 — Silent Keep-Alive (Prevents the stall):**
   - Watches CoreAudio `kAudioHardwarePropertyDefaultOutputDevice` and `kAudioHardwarePropertyDevices`.
   - Whenever an output device matching `KiiP` is connected and selected as the Default Output, it attaches a real-time-safe `AudioDeviceIOProcID` writing digital silence (`memset` zeros).
   - Keeping CoreAudio's IO engine active prevents `usbaudiod` from tearing down and rapidly restarting the USB isochronous pipes between tracks or app pauses.
   - Automatically detaches when you switch output to another device, toggle your KVM away from the Mac, or put the Mac to sleep (resuming after wake/reconnect).

2. **Layer 2 — Real-Time Overrun Auto-Recovery (Fallback):**
   - Streams `usbaudiod` logs in real time for `bad status 0xe00002e8`.
   - If an overrun still occurs (for instance, right when switching back on the KVM), it mutes the fallback speaker (`Mac mini Speakers` / `BuiltInSpeakerDevice`), switches Default Output to it for 750 ms so `usbaudiod` resets USB pipes cleanly, switches back to KiiP M9, restores the fallback device's original mute state, and re-engages Layer 1 keep-alive (protected by a 5 s cooldown and 3-per-30 s circuit breaker).

## Install

```bash
./install.sh
```

This compiles `main.swift` to `~/.local/bin/kiip-audio-guard` and registers/starts `~/Library/LaunchAgents/com.ilmimris.kiip-audio-guard.plist`.

> **Note:** Because KiiP M9 exposes both audio output and microphone input streams, macOS will show a one-time permission prompt (`"kiip-audio-guard" would like to access the microphone`) when CoreAudio attaches the keep-alive `IOProc`. Click **Allow** (or **Don't Allow**—it only outputs silence).

## Usage & Diagnostics

- Check current status:
  ```bash
  ~/.local/bin/kiip-audio-guard --status
  ```
- Trigger a one-shot silent toggle reset manually:
  ```bash
  ~/.local/bin/kiip-audio-guard --reset-now
  ```
- View daemon logs:
  ```bash
  tail -f ~/Library/Logs/kiip-audio-guard.log
  ```

## Uninstall

```bash
./uninstall.sh
```
