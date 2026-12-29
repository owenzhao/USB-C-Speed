# USB-C Speed

USB-C Speed is a macOS menu bar utility that shows the live connection status of USB, Thunderbolt, and USB4 devices. It helps identify when a cable, dock, or port is limiting a high-speed device.

![USB-C Speed compact connection view](assets/sc-current.png)
![USB-C Speed expanded device tree](assets/sc-detail.png)

## Features

- Shows USB devices, hubs, and their reported link speeds.
- Shows Thunderbolt / USB4 buses, port status, and current connection speeds.
- Expands device entries to reveal system-reported vendor, product, media, and power-allocation details.
- Shows S.M.A.R.T. health for attached USB and Thunderbolt hard drives, plus wear, spare capacity, and lifetime writes for SSDs when the drive reports them. This is read with the bundled `smartctl`; no separate installation is needed.
- Refreshes automatically and sends macOS notifications when devices are connected or removed.
- Lives in the menu bar and shows battery level and charging status for connected Bluetooth devices.
- Registers as a login item after the first launch to keep monitoring device connections.

## Requirements

- macOS 26 or later

## Usage

Launch the app once; it stays available from the menu bar. Click the bolt icon for a compact connection summary, then switch to the detailed view to inspect the device tree, reported speeds, and port status.

## Website

Visit the [USB-C Speed website](https://owenzhao.github.io/USB-C-Speed/) for an overview of the app, how it works, and information about its creator. The website automatically follows your system light or dark appearance.

## Development

Open `USB-C Speed.xcodeproj` in Xcode and run the app. The project embeds the prebuilt `smartctl` from `vendor/smartmontools`; to rebuild it from the pinned upstream source, run `scripts/update-smartmontools.sh` on macOS with the Xcode Command Line Tools.

## License

USB-C Speed is available under the [MIT License](LICENSE). It bundles `smartctl` from smartmontools under GPLv2; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for the version, source, and license details.
