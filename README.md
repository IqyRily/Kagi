# Kagi

![Kagi Promo Banner](./promo-banner.jpg)

**Kagi** is a lightweight macOS menu bar application that exposes your Mac's system controls as native Apple HomeKit accessories using pure Swift and [HAP](https://github.com/Bouke/HAP).

## Features

- **Macbook Lock** — Lock your Mac screen remotely from Apple Home.
- **Kecerahan Layar** — Adjust display brightness (0–100%) and dim/wake controls.
- **Mode Hangat (Night Shift)** — Toggle macOS Night Shift on or off.
- **Keep Awake** — Prevent your Mac from sleeping using `caffeinate`.
- **Volume Mac** — Control system output volume and mute state natively via CoreAudio.
- **Menu Bar App & QR Pairing** — Displays a unique HomeKit setup code and scannable QR code directly from the menu bar, with optional Auto-Start at Login.

## Requirements

- macOS 13.0 or later
- Swift 5.8+ (for building from source)
- Apple Home app on iPhone, iPad, or Mac

## Build from Source

```bash
cd Kagi
swift build -c release
```

The compiled binary will be at `Kagi/.build/release/Kagi`.

## Pairing with Apple Home

1. Launch **Kagi**.
2. Click the lock icon in the macOS menu bar and select **Tampilkan QR Code Pairing**.
3. Open the **Home** app on your iPhone/iPad, tap **+** → **Add Accessory**, and scan the QR code (or enter the PIN shown in the menu).

A unique HomeKit setup code is automatically generated on first launch and stored in `~/Library/Application Support/Kagi/setup_code.txt`.
