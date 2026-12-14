<p align="center"><img src="docs/icon.png" width="128" alt="DFU Reset icon"></p>

<h1 align="center">DFU Reset</h1>

<p align="center">A small native macOS app that fully resets an Apple silicon Mac over a USB-C cable:<br>
it puts the target Mac into DFU mode automatically, then erases it and reinstalls the latest macOS.</p>

<p align="center"><a href="https://github.com/mgi1913/DFU-Reset/releases/latest"><img src="https://img.shields.io/github/v/release/mgi1913/DFU-Reset?label=Download&logo=apple&style=for-the-badge&color=0a84ff" alt="Download DFU Reset"></a></p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-000000?logo=apple" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-M1%20and%20later-555555" alt="Apple silicon">
  <img src="https://img.shields.io/badge/SwiftUI-native-F05138?logo=swift&logoColor=white" alt="SwiftUI">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/mgi1913/DFU-Reset?color=2ea44f" alt="MIT license"></a>
</p>

---

<table>
  <tr>
    <td width="50%"><img src="docs/screenshot-choose-light.png" alt="Choose the Mac to reset"><br>
      <b>1. Pick the Mac to reset.</b> Every Apple silicon model, with a check that everything is ready before you start.</td>
    <td width="50%"><img src="docs/screenshot-dfu-light.png" alt="Target Mac connected and in DFU mode"><br>
      <b>2. Connect it and enter DFU.</b> The diagram shows which port to use. One click puts the Mac in DFU mode, no key combination needed.</td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/screenshot-choose-dark.png" alt="Choose the Mac to reset, dark mode"><br>
      <b>Light and dark mode.</b> The app follows your Mac's appearance and language (English or French).</td>
    <td width="50%"><img src="docs/screenshot-restore-dark.png" alt="Restore in progress, dark mode"><br>
      <b>3. Erase and restore.</b> The latest macOS (or an older one) is downloaded and installed, with live progress.</td>
  </tr>
</table>

## What it does

1. **Pick the Mac to reset.** A diagram shows which port is its DFU port (from [Apple's DFU port table](https://support.apple.com/120694)), and the app shows when the cable is connected.
2. **Enter DFU.** One click: the app sends the DFU command over the USB-C cable to the target Mac, even when it is turned off. No key combination needed. **Exit DFU** restarts it normally, without erasing anything.
3. **Erase and restore.** The app checks that the Mac in DFU is the model you picked, then downloads the latest macOS and restores the target Mac with Apple Configurator, with a progress bar.
   **Other version**: the menu lists the latest release of each macOS that Apple still signs (list from [ipsw.me](https://ipsw.me), files downloaded from Apple into Downloads; an interrupted download resumes). The file is the same for every Apple silicon Mac, but older versions don't install on newer chips (an M4 needs macOS 15 or later): once the Mac is in DFU, the list keeps only the versions it accepts, and the app warns you if the chosen one won't install. Or pick an `.ipsw` file you already have.
   Or **revive without erasing**: reinstalls the firmware and recovery system with the latest macOS and keeps the data. Try it first on a Mac that won't start.

Every problem is reported in plain words: no cable detected, target not responding, wrong Mac connected, no internet, not enough disk space, download failure, target lost during the restore…

The interface is in French when your Mac is set to French, in English otherwise.

## Requirements

| | |
|---|---|
| **Host Mac** (runs the app) | Apple silicon, macOS 14 or later |
| **Software** | [Apple Configurator](https://apps.apple.com/app/apple-configurator/id1037126344) (free, Mac App Store) |
| **Target Mac** (gets erased) | Apple silicon |
| **Cable** | USB-C **data** cable (USB 3 or Thunderbolt), plugged directly (no hub or dock) into the target's DFU port |
| **Disk space** | about 25 GB free on the host, for the macOS image |

## Install

1. Download `DFU-Reset-x.y.dmg` from the [latest release](https://github.com/mgi1913/DFU-Reset/releases/latest) and open it.
2. Drag **DFU Reset.app** onto the Applications shortcut.
3. The app is not notarized by Apple, so the first launch is blocked: open **System Settings › Privacy & Security** and click **Open Anyway**.
   Or, in Terminal: `xattr -dr com.apple.quarantine "/Applications/DFU Reset.app"`

**Updates** (from 1.0.1): when a new version is out, an orange icon appears next to the version at the bottom of the window. Click it, then **Install and relaunch**.

## First launch: permissions

The app asks for everything **once, at launch**, so that nothing can interrupt a restore:

- **Administrator password, once.** Sending the DFU command needs root. The app installs a root-owned copy of `macvdmtool` in `/usr/local/libexec/dfureset/` and a sudo rule in `/etc/sudoers.d/dfureset` that allows **only that tool** without a password.
  To remove it: `sudo rm -r /etc/sudoers.d/dfureset /usr/local/libexec/dfureset`
- **USB accessories.** In **System Settings › Privacy & Security**, set **Allow accessories to connect** to **Automatically When Unlocked**. Otherwise macOS may block the target Mac when it restarts during the restore. Apps can't change or read this setting, so the app only reminds you (with a button that opens it).
- **Sleep and screen lock** are blocked automatically by the app during a restore.

## Compatibility

DFU Reset works with **Apple silicon Macs** (M1 and later), both as the host and as the target. If automatic DFU doesn't respond on a model, the app shows the manual key combination to enter DFU mode.

## Good to know

- **Everything on the target Mac is erased.** The app asks for confirmation first.
- **Activation Lock is not removed.** After the restore, the target Mac may ask for Wi-Fi to activate, and for its previous owner's Apple Account if Find My was on.
- **Error 4042** ("Gave up waiting for device to transition") means the target restarted at the end of the restore but didn't come back on the cable, most often because the host Mac locked. Put it back in DFU and try again.

## Build from source

```sh
./build.sh                         # builds build/DFU Reset.app and the release DMG, and runs the self-test
open "build/DFU Reset.app"
```

Requires Xcode (or the Command Line Tools). `build.sh` fetches a pinned version of [macvdmtool](https://github.com/AsahiLinux/macvdmtool) and applies two unmerged fixes from its pull requests:
[#19](https://github.com/AsahiLinux/macvdmtool/pull/19) (slow replies on M4/M5 hosts) and
[#20](https://github.com/AsahiLinux/macvdmtool/pull/20) (use the port that is actually connected).

## Credits

- [macvdmtool](https://github.com/AsahiLinux/macvdmtool) by the Asahi Linux contributors (Apache-2.0): sends the DFU command over USB-C. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

[MIT](LICENSE). `macvdmtool` is distributed under its own Apache-2.0 license.
