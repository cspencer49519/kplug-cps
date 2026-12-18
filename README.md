<div align="center">

# KPlug CPS

**Program a Baofeng DM-32UV from your Mac, over Bluetooth or USB.**

[![Release](https://img.shields.io/github/v/release/cspencer49519/kplug-cps)](https://github.com/cspencer49519/kplug-cps/releases/latest) ![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-black?logo=apple) ![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-black) [![MIT License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[Install](#install) · [Public safety](#public-safety-channels) · [Repeaters](#repeaters) · [Duplicates](#duplicates) · [What works](#what-works) · [Before you connect](#before-you-connect) · [btprobe](#btprobe) · [Build](#build-and-test)

<img src="docs/images/channels.png" width="850" alt="The channel list in KPlug CPS: a toolbar, a sidebar of tables and the channel table">

</div>

KPlug CPS is a Mac app that reads, edits and writes the codeplug of a Baofeng DM-32UV running RadioFoundry-based
firmware. It connects through a Baofeng BT-A1D Bluetooth programming adapter (it shows up as `BF_Writer_...`) or a USB
programming cable.

The editor itself is the Open25-DM32 web codeplug editor, bundled in the app. KPlug CPS gives it a Mac look, adds the
connection to the radio, which Safari's engine doesn't have, checks every request before it is sent, and adds searches
for local public safety frequencies and repeaters.

## Features

- **Bluetooth or USB**: read and write through the BT-A1D adapter, without a cable, or through a USB programming cable.
- **The whole codeplug**: channels, zones, contacts, RX group lists, DTMF contacts, APRS, the DMR ID database and the
  radio's settings.
- **Public safety near you**: find the fire, police, EMS and local government frequencies licensed near a ZIP code, tick
  the ones you want, and add them as receive-only channels. Works offline.
- **Repeaters near you**: DMR, P25 and NXDN repeaters from RadioID.net, and FM repeaters from a CHIRP file you download
  from RepeaterBook, with their colour codes, NACs, RANs and tones.
- **No duplicates**: searches never add a channel you already have unless you allow it, and **Duplicates…** finds and
  removes copies already in the codeplug.
- **Made for editing**: change many channels at once, filter, reorder, undo and redo.
- **A Mac app**: a compact single window that follows light and dark mode and your accent colour.
- **Files**: save and open codeplugs, and move tables in and out as CSV.
- **Careful writes**: only what changed is sent, then read back and checked. Untested firmware is refused.
- **Private**: the public safety data ships with the app. The only time it goes online is when you search for repeaters,
  and then it asks RadioID.net for your state's list and nothing else.

## Screenshots

| Public safety search | Repeaters |
|---|---|
| <img src="docs/images/public-safety.png" alt="The public safety search: a ZIP code, presets for agencies and modes, and a list of frequencies with checkboxes"> | <img src="docs/images/repeaters.png" alt="The repeater search: DMR, P25 and NXDN repeaters with colour codes, NACs and RANs"> |
| Tick the agencies and modes you want, then single channels. | DMR, P25, NXDN and FM repeaters, with their codes and tones. |

| Duplicates | Dark mode |
|---|---|
| <img src="docs/images/duplicates.png" alt="Groups of duplicate channels, the first of each kept and the others ticked for removal"> | <img src="docs/images/dark.png" alt="The channel list in dark mode"> |
| Find copies by settings or by name, and choose which go. | Follows the Mac's appearance. |

| Write |
|---|
| <img src="docs/images/write.png" width="420" alt="The question before a write, with the number of bytes to send"> |
| See how much will be sent before anything is written. |

<sub>Taken with RadioFoundry's simulated radio and a made-up codeplug. The public safety results are real, for a ZIP code in Denver; the repeaters are made up.</sub>

## Public safety channels

Click **Public Safety…** above the channel table and type a ZIP code. The app lists every fire, police, EMS and local
government frequency licensed within the radius you choose, and the 19 national interoperability channels (VCALL10,
VTAC11–14, VFIRE21–26, VMED28–29, VLAW31–32, UCALL40, UTAC41–43).

- **You choose what goes in**: every frequency has its own checkbox. The checkboxes for kinds of agency (Fire, Police,
  EMS, Local government, Other, Interop) and for modes (FM, P25, DMR, NXDN) tick or untick all their rows at once, and
  **Select All** and **Select None** act on the rows the filter shows.
- **Receive-only**: the channels are added with transmit turned off and at low power, in a zone for each kind of agency
  (for example `Fire 80202`). Undo takes them all out again.
- **Offline**: the search runs on data that ships with the app, so nothing is looked up online.

What to expect:

- The data is the FCC's licence records: what an agency is licensed for, not what it uses today. Some channels will be
  quiet, and names are the licence holder's, so a city's police and fire often show up as **Local government**.
- Many cities run police on 700/800 MHz systems, outside the DM-32UV's bands. Trunked systems in its bands aren't listed
  either: the firmware can follow P25 trunking, but a trunked channel needs the control channel and system IDs (WACN,
  System ID), and the FCC data doesn't have them.
- Tones, P25 NACs and DMR colour codes aren't in the FCC data. Receive is left open, and DMR channels get colour code 1.
- Listening is legal in most of the US, but a few states limit scanners in vehicles. Check your state's law. Never
  transmit on these channels.

The data comes from the FCC's [ULS licence database](https://www.fcc.gov/uls/transactions/daily-weekly) (Public Safety
Pool licences, `l_LMpriv.zip`) and the Census Bureau's
[ZIP code gazetteer](https://www.census.gov/geographies/reference-files/time-series/geo/gazetteer-files.html). Both are
public domain. `tools/build-public-safety.py` turns them into `app/data`, and each release ships with fresh data.

## Repeaters

Click **Repeaters…** above the channel table and type a ZIP code.

- **Digital repeaters from RadioID.net**: the app downloads the DMR, P25 and NXDN repeaters of every state within your
  radius and keeps them on your Mac, so the next search is instant. **Update from RadioID** fetches them again. Only the
  state's name is sent. RadioID's data is for personal use, so it isn't shipped with the app.
- **FM repeaters from RepeaterBook**: download a CHIRP export of your area from [RepeaterBook](https://www.repeaterbook.com)
  and choose **Open CHIRP File…**. Any CHIRP CSV works. RepeaterBook marks some repeaters only as `DIG` (digital, mode
  not given): the app fills those in from RadioID when it has a repeater on the same frequency, and leaves out the rest.
- **You choose what goes in**: a checkbox on every repeater, and presets for FM, P25, DMR, NXDN and GMRS.
- **Transmit only where it's allowed**: channels can transmit only when both frequencies are in the 2 m or 70 cm
  amateur bands. GMRS and everything else is added receive-only: the DM-32UV isn't certified for GMRS.
- DMR channels get timeslot 1 and no talkgroup: choose a TX Contact before you transmit. Repeaters outside the radio's
  bands (such as 900 MHz) are left out.

Repeater data courtesy of [RadioID.net](https://radioid.net) and, from your own downloads,
[RepeaterBook.com](https://www.repeaterbook.com).

## Duplicates

A channel counts as a duplicate of another when both have the same receive and transmit frequencies and mode, and for
digital channels the same colour code, NAC or RAN.

- **Searches don't add duplicates**: in **Public Safety…** and **Repeaters…**, a row that is already in the codeplug is
  marked *In codeplug as …*, and a row that repeats another is marked *Same as …* (an interop channel's own name wins,
  then the nearest). They aren't ticked and can't be, until you turn on **Allow duplicates**. A channel never gets the
  name of one already there.
- **Duplicates…** above the channel table finds the copies already in the codeplug, by settings or by name. Here talk
  group and timeslot count too, so a hotspot's channels to different talk groups aren't duplicates. The first of each
  group stays and the others are ticked for removal; untick any you want to keep. A zone that held a removed channel
  gets the one that stays. Undo puts everything back.

## What works

| Radio | Firmware | Read | Write |
|---|---|---|---|
| DM-32UV | [Open25-DM32](https://github.com/donttellmeimcute/DM32-nxdn-p25), build `11fd0ff8-p25p2` | ✅ | ✅ |
| DM-32UV | other RadioFoundry-based builds | untested | ⛔ refused |
| DM-32UV | Baofeng's original firmware | ❌ | ❌ |

This is an early version, tried on one radio. Other radios the bundled editor lists are untested, and the app refuses to
write to them.

## Before you connect

> [!WARNING]
> **Programming can key the transmitter**: the data line of the K-plug is also PTT. Use a dummy load or the lowest power.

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
- It doesn't go online except to download repeaters from RadioID.net when you search for them. The bundled page is
  blocked from every web address, and the public safety search uses only the data in the app.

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

To refresh the public safety data, download the two files named in `tools/build-public-safety.py` and run:

```
tools/build-public-safety.py l_LMpriv.zip 2025_Gaz_zcta_national.zip 2025_Gaz_place_national.zip app/data
```

`SHOTS=/some/folder` with `CPS_SIM` set makes the README's screenshots, in light and dark mode:
`cd app && swift test --filter testScreenshots`.

## Licence and credits

KPlug CPS and btprobe are under the MIT License (`LICENSE`).

Public safety data: FCC Universal Licensing System and U.S. Census Bureau, both public domain.

The editor in `app/site` is an unmodified copy of part of
[dm32-web-cps-flasher](https://github.com/donttellmeimcute/dm32-web-cps-flasher) (commit `a7a81da4`), © 2026 The
RadioFoundry Authors and lyra XE1POC, MIT License (`app/site/LICENSE`, `app/site/NOTICE`).

Not affiliated with Baofeng. Baofeng is a trademark of its owner.
