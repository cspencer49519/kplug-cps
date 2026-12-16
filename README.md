# KPlug CPS

A Mac app that reads, edits and writes the codeplug of a Baofeng DM-32UV running RadioFoundry-based firmware, through
a Baofeng BT-A1D Bluetooth programming adapter (it shows up as `BF_Writer_...`) or a USB programming cable.

The editor itself is the Open25-DM32 web codeplug editor, bundled in the app. KPlug CPS adds the connection to the
radio, which Safari's engine doesn't have, and checks every request before it is sent.

## What works

| Radio | Firmware | Read | Write |
|---|---|---|---|
| DM-32UV | [Open25-DM32](https://github.com/donttellmeimcute/DM32-nxdn-p25), build `11fd0ff8-p25p2` | yes | yes |
| DM-32UV | other RadioFoundry-based builds | untested | refused |
| DM-32UV | Baofeng's original firmware | no | no |

This is an early version, tried on one radio. Other radios the bundled editor lists are untested, and the app refuses to
write to them.

## Before you connect

- **Programming can key the transmitter**: the data line of the K-plug is also PTT. Use a dummy load or the lowest power.
- Save the codeplug to a file before the first write.
- Don't disconnect the radio during a write. The DM-32UV stores blocks one by one, so a write cut short leaves a mix of
  the old and the new codeplug until you write again.

## Install

Needs an Apple silicon Mac with macOS 14 or later.

1. Download the zip from [Releases](../../releases), unzip it and move `KPlug CPS.app` to Applications.
2. Open it. The app isn't notarized by Apple, so macOS blocks it the first time: go to System Settings > Privacy &
   Security, and click **Open Anyway**.
3. Click **Read from Radio**, choose the adapter or cable, and allow Bluetooth when asked.

A large DMR ID database takes most of an hour to read over Bluetooth. Choose **Skip** unless you need it; a write then
leaves the radio's database as it is.

## What the app will not do

- It writes only to the firmware builds listed in `RadioSession.tested`, and only to the codeplug's own blocks.
- It doesn't flash firmware, write calibration, change hardware options or claim a radio's storage.
- It sends nothing to the internet: the bundled page is blocked from every web address.

## btprobe

`probe/` holds a command-line tool that can only read. It finds adapters, asks a radio for its firmware version, backs up
the whole codeplug and compares the radio with a backup:

```
cd probe && swift build
.build/debug/btprobe scan
.build/debug/btprobe ask BF_Writer
.build/debug/btprobe backup BF_Writer backup.bin
.build/debug/btprobe compare BF_Writer backup.bin
```

Backups can hold your DMR ID and encryption keys. Don't share them.

## Build and test

```
app/build.sh                      # makes app/build/KPlug CPS.app
cd probe && swift test
cd app && swift test
```

The app's editor tests run the real page against RadioFoundry's simulated radio and are skipped without it. Build
`tests/host/cpsSim` in a [RadioFoundry](https://github.com/radiofoundry/radiofoundry) source tree and set `CPS_SIM` to
its path.

## Licence and credits

KPlug CPS and btprobe are under the MIT License (`LICENSE`).

The editor in `app/site` is an unmodified copy of part of
[dm32-web-cps-flasher](https://github.com/donttellmeimcute/dm32-web-cps-flasher) (commit `a7a81da4`), © 2026 The
RadioFoundry Authors and lyra XE1POC, MIT License (`app/site/LICENSE`, `app/site/NOTICE`).

Not affiliated with Baofeng. Baofeng is a trademark of its owner.
