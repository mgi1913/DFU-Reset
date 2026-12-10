<p align="center"><img src="docs/icon.png" width="128" alt="DFU Reset icon"></p>

<h1 align="center">DFU Reset</h1>

<p align="center">A small native macOS app that fully resets an Apple silicon Mac over a USB-C cable:<br>
it puts the target Mac into DFU mode automatically, then erases it and reinstalls the latest macOS.</p>

---

## What it does

1. **Pick the Mac to reset.** A diagram shows which port is its DFU port (from [Apple's DFU port table](https://support.apple.com/120694)).
2. **Enter DFU.** One click: the app sends the DFU command over the USB-C cable to the target Mac, even when it is turned off. No key combination needed.
3. **Erase and restore.** The app downloads the latest macOS and restores the target Mac with Apple Configurator, with a progress bar.

Every problem is reported in plain words: no cable detected, target not responding, no internet, not enough disk space, download failure, target lost during the restore…

The interface is in French when your Mac is set to French, in English otherwise.

## Requirements

| | |
|---|---|
| **Host Mac** (runs the app) | Apple silicon, macOS 14 or later |
| **Software** | [Apple Configurator](https://apps.apple.com/app/apple-configurator/id1037126344) (free, Mac App Store) |
| **Target Mac** (gets erased) | Apple silicon |
| **Cable** | USB-C **data** cable (USB 3 or Thunderbolt), plugged into the target's DFU port |
| **Disk space** | about 25 GB free on the host, for the macOS image |

## Install

1. Download `DFU-Reset-x.y.zip` from the [latest release](https://github.com/Go0ners/DFU-Reset/releases/latest) and unzip it.
2. Move **DFU Reset.app** to your Applications folder.
3. The app is not notarized by Apple, so the first launch is blocked: open **System Settings › Privacy & Security** and click **Open Anyway**.
   Or, in Terminal: `xattr -dr com.apple.quarantine "/Applications/DFU Reset.app"`

## First launch: permissions

The app asks for everything **once, at launch**, so that nothing can interrupt a restore:

- **Administrator password, once.** Sending the DFU command needs root. The app installs a root-owned copy of `macvdmtool` in `/usr/local/libexec/dfureset/` and a sudo rule in `/etc/sudoers.d/dfureset` that allows **only that tool** without a password.
  To remove it: `sudo rm -r /etc/sudoers.d/dfureset /usr/local/libexec/dfureset`
- **USB accessories.** In **System Settings › Privacy & Security**, set **Allow accessories to connect** to **Automatically When Unlocked**. Otherwise macOS may block the target Mac when it restarts during the restore. Apps can't change or read this setting, so the app only reminds you (with a button that opens it).
- **Sleep and screen lock** are blocked automatically by the app during a restore.

## Compatibility

| | Status |
|---|---|
| MacBook Air M3 target, MacBook Pro 14" M5 host | ✅ tested: automatic DFU and full restore |
| DFU port location, all listed models | ✅ from Apple's table |
| Restore (Apple's `cfgutil`) | ✅ expected to work on any Apple silicon Mac |
| Automatic DFU on M1, M2, M3 targets | 🟡 expected to work (original use case of `macvdmtool`) |
| Automatic DFU on M4 and later targets | 🔴 uncertain ([macvdmtool#21](https://github.com/AsahiLinux/macvdmtool/issues/21)): use the manual DFU shown in the app |
| Intel Macs | ❌ not supported |

## Good to know

- **Everything on the target Mac is erased.** The app asks for confirmation first.
- **Activation Lock is not removed.** After the restore, the target Mac may ask for Wi-Fi to activate, and for its previous owner's Apple Account if Find My was on.
- **Error 4042** ("Gave up waiting for device to transition") means the target restarted at the end of the restore but didn't come back on the cable, most often because the host Mac locked. Put it back in DFU and try again.

## Build from source

```sh
./build.sh                         # builds build/DFU Reset.app and runs the self-test
open "build/DFU Reset.app"
```

Requires Xcode (or the Command Line Tools). `build.sh` fetches a pinned version of [macvdmtool](https://github.com/AsahiLinux/macvdmtool) and applies two unmerged fixes from its pull requests:
[#19](https://github.com/AsahiLinux/macvdmtool/pull/19) (slow replies on M4/M5 hosts) and
[#20](https://github.com/AsahiLinux/macvdmtool/pull/20) (use the port that is actually connected).

## Credits

- [macvdmtool](https://github.com/AsahiLinux/macvdmtool) by the Asahi Linux contributors (Apache-2.0): sends the DFU command over USB-C. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Mac pictures are read at runtime from macOS itself (the ones shown in *About This Mac*); none are bundled.

## License

[MIT](LICENSE). `macvdmtool` is distributed under its own Apache-2.0 license.
