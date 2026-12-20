<p align="center"><img src="icons/app-icon.png" width="160" alt="HDR Lock"></p>

# HDR Lock

*English · [Português](README.pt-PT.md)*

A tiny macOS menu bar app that puts your external display in
**10-bit · HDR10 · RGB (4:4:4) · Full Range**, the best signal the display accepts, and
keeps it there: at login, after sleep, when you replug the cable, when the resolution
changes. When that mode isn't available, it tells you why.

## Why

I built this to get the most out of my monitor (a VG32AQL1A, 2560×1440, on an Apple
Silicon Mac).

At 120 Hz with HDR on, macOS picks **10-bit HDR10 YCbCr 4:2:2 Limited Range** on its own,
and System Settings has no option to change it. That costs picture quality in two ways:

- **YCbCr 4:2:2**: color is sent at half the horizontal resolution (*chroma
  subsampling*). It shows on colored text and fine edges, which get fringes.
- **Limited Range**: values run from 64 to 940 (in 10-bit) instead of 0 to 1023. If the
  display doesn't convert it properly, blacks look grey and whites look dull.

Yet the link can carry **10-bit RGB Full Range with HDR10 at 120 Hz**: full color on every
pixel (4:4:4) and the whole range. macOS just doesn't choose it, and doesn't let you
choose it either.

[BetterDisplay](https://github.com/waydabber/BetterDisplay) can do this (and a hundred
other things). HDR Lock does only this: a small, zero-configuration app, signed and
notarized.

## What macOS offers

For each resolution and refresh rate, WindowServer has a list of output modes. On my
display, at 2560×1440 @ 120 Hz, it's this (`HDRLock --list`):

```
* 0 10-bit HDR10 RGB Full Range <- target
  1 10-bit HDR10 YCbCr 4:2:2 Limited Range      ← what macOS picks by itself
  2 10-bit SDR RGB Full Range
  3 10-bit SDR YCbCr 4:2:2 Limited Range
  4 8-bit SDR RGB Full Range
  5 8-bit SDR YCbCr 4:4:4 Limited Range
  6 8-bit SDR YCbCr 4:2:2 Limited Range
```

## When it isn't available: bandwidth

10-bit RGB needs 30 bits per pixel, blanking included. `HDRLock --diagnose` shows how
much each refresh rate needs and what the link carries:

```
DisplayPort link: 4 lanes at 5.4 Gbps (HBR2) (about 17.3 Gbit/s usable).
Display advertises 10-bit HDR10 RGB Full Range: yes
  2560×1440 @ 144 Hz   17.8 Gbit/s  ✗
  2560×1440 @ 120 Hz   14.9 Gbit/s  ✓  ← current
  2560×1440 @  60 Hz    9.4 Gbit/s  ✓
```

So on my setup 120 Hz fits and 144 Hz doesn't, by a little. My display's DisplayPort input
is 1.2 (HBR2), so that's a hardware limit: **120 Hz is the best it can do with 10-bit RGB
Full Range**, which is why HDR Lock runs it there. A display with DisplayPort 1.4 (HBR3,
about 25.9 Gbit/s) and a DP 1.4 cable would carry 144 Hz too. When the mode is missing,
the menu explains why:

- the display doesn't advertise HDR10, or doesn't advertise 10-bit RGB Full Range;
- the current refresh rate needs more bandwidth than the link carries, with the rates
  that do work;
- the connection is **HDMI**: HDMI 2.0 carries about 14.4 Gbit/s, so use DisplayPort 1.2
  or newer (a USB-C/Thunderbolt to DisplayPort cable works) or HDMI 2.1 on both ends;
- only **2 of 4** DisplayPort lanes are in use (common with USB-C hubs and docks);
- the link runs at **DisplayPort 1.2** speed: a DP 1.4 cable only helps if the display's
  input is DP 1.4 too (macOS doesn't expose which side is the limit). If the display is
  DP 1.2, the app tells you the highest refresh rate that works.

## How it works

- Each output mode is a 16-byte *LinkDescription*: `{BitDepth, Range, EOTF,
  PixelEncoding}`. The app reads the list with `SLSGetDisplayOutputModeLinkDescriptions`
  and asks WindowServer for `{10, Full, PQ, RGB}` with `SLSSetDisplayOutputMode` (private
  SkyLight APIs). macOS itself turns HDR on and saves the choice in
  `/Library/Preferences/com.apple.windowserver.displays.plist`.
- To confirm what's actually on the cable, it reads (read-only) the display DCP's active
  *color element* through `IOMobileFramebuffer` and matches it against the
  `ColorElements` list in the IORegistry. The diagnosis also uses `TimingElements` (which
  color modes each timing allows) and `IOPortTransportStateDisplayPort` (port type, lanes,
  link rate).
- It checks again at launch, when displays change
  (`CGDisplayRegisterReconfigurationCallback`), after sleep and every 30 s. If the mode is
  already right, it does nothing.
- If another app keeps changing the mode at the same time (BetterDisplay, for example),
  HDR Lock notices the tug of war and pauses for a minute instead of looping.
- The private APIs are loaded at run time (`dlopen`/`dlsym`). Nothing private is linked
  into the binary, and the app runs under the hardened runtime notarization requires.

## Install

1. Download `HDR-Lock-macos.dmg` from the [latest release](../../releases/latest).
2. Open it and drag **HDR Lock** to **Applications**.
3. Open the app. A sun appears in the menu bar, and on first launch it registers itself to
   open at login (you can turn that off in the menu). It only does that from an
   Applications folder, never from the DMG, and only one copy of the app runs at a time.

The DMG and the app are signed with a Developer ID and notarized by Apple. To check:

```bash
spctl --assess --type open --context context:primary-signature -v HDR-Lock-macos.dmg
spctl --assess --type execute -v "/Applications/HDR Lock.app"
```

If you use BetterDisplay, quit it and remove it from login items, or both apps will fight
over the same mode.

## Menu

| Item | What it does |
| --- | --- |
| ✓ / ✗ *Display: current mode* | The mode on the cable right now |
| *Why it isn't available* | Shown when the mode is missing (see above) |
| Apply Now | Applies the mode right away |
| Keep It Enforced | Re-applies it whenever it changes (on by default) |
| Open at Login | Login item (`SMAppService`) |

Icon: filled ☀︎ = in the right mode; ☀︎ with a warning = it isn't (or the mode doesn't
exist at this resolution/refresh rate).

## Languages

English by default, and Portuguese (Portugal). macOS picks the language from System
Settings ▸ General ▸ Language & Region. The translations live in
`Resources/<language>.lproj/Localizable.strings`: to add a language, copy
`en.lproj`, translate the values and add its code to `CFBundleLocalizations` in
`Info.plist`. Mode names (`10-bit HDR10 RGB Full Range`) stay in English on purpose.

## Command line

```bash
"/Applications/HDR Lock.app/Contents/MacOS/HDRLock" --status     # current mode and whether it's ok
"/Applications/HDR Lock.app/Contents/MacOS/HDRLock" --list       # available output modes
"/Applications/HDR Lock.app/Contents/MacOS/HDRLock" --diagnose   # link, bandwidth per refresh rate, reasons
"/Applications/HDR Lock.app/Contents/MacOS/HDRLock" --apply      # apply the mode and exit
"/Applications/HDR Lock.app/Contents/MacOS/HDRLock" --login      # login item state
```

## Requirements and limits

- An Apple Silicon Mac with macOS 13 or later. Tested on macOS 27.2 (M6).
- An external HDR display that offers 10-bit RGB Full Range at the resolution and refresh
  rate in use. If it doesn't, the app explains why and changes nothing.
- It uses private Apple APIs. A macOS update may break it; if so, the menu says
  "This version of macOS is not supported".

## Build

Only needs the Xcode Command Line Tools:

```bash
scripts/pack-macos.sh      # dist/HDR Lock.app and dist/HDR-Lock-macos.dmg (ad-hoc signed)
scripts/check-dmg.sh       # checks the DMG contents
```

The artwork comes from `scripts/render-icons.swift` (app icon and DMG background), and the
DMG window from `scripts/dmg-layout.sh`, which writes `icons/dmg.DS_Store`. You only need
to run those two when the look changes. The DMG window is 920 pt wide: recent Finder
versions won't make it narrower.

## Signing

The release workflow (`.github/workflows/release.yml`, on a `vX.Y.Z` tag matching the
version in `Info.plist`) signs and notarizes the app and the DMG when these secrets exist
in the repo (Settings → Secrets and variables → Actions). Without them the release is
ad-hoc signed and the workflow warns.

| Secret | What it is |
| --- | --- |
| `MACOS_CERTIFICATE_P12` | **Developer ID Application** certificate exported from Keychain as `.p12`, base64 (`base64 -i cert.p12 \| pbcopy`) |
| `MACOS_CERTIFICATE_PASSWORD` | The password the `.p12` was exported with |
| `MACOS_SIGN_IDENTITY` | The certificate name, e.g. `Developer ID Application: Name (TEAMID)` |
| `APPLE_API_KEY_P8` | App Store Connect API key (`.p8`, *Developer* role), base64 |
| `APPLE_API_KEY_ID` | That key's *Key ID* |
| `APPLE_API_ISSUER_ID` | The team's *Issuer ID* (a UUID) |

`scripts/pack-macos.sh` signs the app with the hardened runtime and a timestamp, notarizes
it (in a temporary zip) and staples the ticket. Then it builds the DMG with that app,
signs it, notarizes it and staples it too. The release attaches the DMG, a `SHA256SUMS`
file and a GitHub build provenance attestation.

## License

[MIT](LICENSE).
