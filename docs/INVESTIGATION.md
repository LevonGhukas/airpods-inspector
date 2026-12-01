# Phase 1 — macOS Diagnostic Interface Investigation

> Case study from the original investigation that led to this tool. Device names, Bluetooth addresses,
> serial numbers and the location/time zone have been removed. Times are the investigating Mac's local time.

Date: 2026-12-01 · Machine: Apple Silicon (arm64), macOS 26.5.2 (25F84) · Xcode 26.6 · Swift 6.3.3
Bluetooth controller: BCM_4388C2, PCIe transport, firmware 23.5.224.1468

All probes below were **read-only**. No pairing, reset, disconnect, or configuration change was performed.

---

## 1. Interfaces tested

| # | Interface | API status | Works without admin? | What it gives for these AirPods |
|---|-----------|-----------|----------------------|---------------------------------|
| 1 | `IOBluetoothDevice.pairedDevices()` | **Public** | Yes | One device "AirPods 4 (ANC)", connected = true, class major 4 / minor 6 (audio/headphones), last-access date. **No battery, no per-bud info.** |
| 2 | `system_profiler SPBluetoothDataType -json` | Public CLI, undocumented JSON keys | Yes | Name, address, vendor 0x004C, product 0x201B, firmware `9B47`, case firmware `9B47`, RSSI, serial numbers for **set, left and right separately**, battery for Case and Right. **`device_batteryLevelLeft` is absent.** |
| 3 | `IOPSCopyPowerSourcesInfo` + `IOPSCopyPowerSourcesList` | **Public** | Yes | Only the Mac's internal battery. Accessories are **not** returned. |
| 4 | `IOPSCopyPowerSourcesByType(0x4 /* kIOPSSourceForAccessories */)` | **Undocumented** (exported IOKit symbol, called via `dlsym`) | Yes | Structured dictionary per part: `Part Identifier` (Case / Right), `Current Capacity`, `Is Charging`, `Is Charged`, `Is Present`, `Low Warn Level`, `Group Identifier`, `Product ID`. **Left is not published** (see §3). |
| 5 | `pmset -g accps` | Public CLI | Yes | Same data as #4 in text form. |
| 6 | `ioreg` (`IOBluetoothDevice`, `BatteryPercent`) | Public CLI | Yes | **Nothing useful** — only the Mac's own Bluetooth serial port. AirPods are not in the IORegistry. |
| 7 | `/Library/Preferences/com.apple.Bluetooth.plist`, `/Library/Bluetooth/` | — | Plist readable but contains only global settings; `/Library/Bluetooth` is **SIP/TCC-protected** | Nothing. Not usable. |
| 8 | Unified log via `/usr/bin/log show` (subsystem `com.apple.bluetooth`, processes `bluetoothd`, `audioaccessoryd`) | Public CLI; **message formats are undocumented and can change with any macOS update** | Yes (≈10 days retained on this machine) | **The richest source by far** — see §2. |

> Note for zsh users: `log` is a zsh builtin. Always call `/usr/bin/log`.

## 2. What the unified log exposes

| Message (process / category) | Data | Notes |
|---|---|---|
| `AADeviceBatteryInfo … Batt L/R/C '±NN.00%' [ls: <UTC time>, sFL: 0xN < … >]` (audioaccessoryd) | Per-component battery %, sign = charging (`+`) / not charging (`-`), last-seen timestamp (UTC), **source flags** | Source flags are the key forensic field: `HeadsetAdv` (bud's own BLE adv), `CaseAdv` (case's BLE adv, relaying bud data), `AACPInfo` (direct AACP control channel). |
| `Update with AACP battery info: id-4(Left) level-N state-N(Charging/Discharging/Disconnected) status-1(Good)` | What the **primary bud** reports about each component over AACP | `status-1(Good)` stayed "Good" even while the bud was Disconnected → **not a battery-health metric**, do not interpret it as one. |
| `AADevicePowerSources … Power source unpublish for battery: Left` | Left battery entry removed from the power-source registry | Explains why `system_profiler`/`pmset` show no Left value. |
| `received role state … primary bud side is "right", secondary connected = No` (bluetoothd, Server.AACP) | Which bud is primary; whether the secondary is linked | **Caveat:** also logged with `No` on 2026-11-27 when both buds worked — emitted at connection start. Not a fault indicator on its own. |
| `received in-ear state update … primary bud state = …, secondary bud state = …` | Per-bud in-ear / in-case state | Secondary = `unknown` throughout the failure period. |
| `Magic pairing completed … status:2, KEY_NOT_FOUND` / `AirPods summary type MagicPairing errorCode N` | iCloud key-exchange result | |
| `ACL disconnected: <addr>, reason …` | Disconnections | |
| `Airpods fw version is …` | Firmware string for the set | `9B47` normally; `36.2.15` appeared only during the re-pairing session on 2026-12-01 14:14–14:40 while the record still showed `CVer '9B47'` → most likely an alternate version format, **not** a left/right mismatch. |

## 3. Metrics: accessible vs. not accessible

| Metric | Left | Right | Case | Source |
|---|---|---|---|---|
| Battery % (current) | Only when the case relays it (`CaseAdv`); currently unpublished | Yes | Yes | IOPS accessory (undoc.), system_profiler, log |
| Charging flag | Only via case relay | Yes | Yes | IOPS accessory, log |
| Battery % history | **Yes, retroactively from the log (~10 days)** | Yes | Yes | log |
| Data source of each reading | Yes | Yes | Yes | log `sFL` flags |
| Bud-to-bud link status | Indirect (AACP role/in-ear state) | — | — | log |
| Serial number | Yes | Yes | Yes (set) | system_profiler |
| Firmware version | **Not per bud** — one value for the set | (same) | Case: yes | system_profiler, log |
| **Battery health / capacity / cycle count** | **Not exposed** | **Not exposed** | **Not exposed** | — |
| Battery voltage, temperature, charge current | **Not exposed** | **Not exposed** | **Not exposed** | — |
| Charging-contact continuity | **Not exposed** | — | — | — |
| Model numbers A3055/A3056/A3059 | **Not exposed** (only product ID 0x201B = "AirPods 4 (ANC)") | | | |

## 4. Live observations of this device (NOT mock data)

Timeline reconstructed from the unified log (local time):

| When | Left earbud | Source |
|---|---|---|
| 2026-11-25 → 27 | 100 %, normal | CaseAdv / HeadsetAdv / AACPInfo |
| 2026-11-27 17:00 → 19:25 | Discharges 100 % → 49 % in use, steady ~1 %/2–3 min | **HeadsetAdv + AACPInfo (direct)** |
| 2026-11-27 19:26 → 20:34 | Placed in case, **charges 49 % → 100 %** normally | CaseAdv |
| 2026-11-28 08:30 | 97 % | CaseAdv |
| *(gap — consistent with the reported 12+ h outside the case)* | | |
| 2026-11-28 11:10 | **1 %, flagged as charging (`+`)** | **CaseAdv only** |
| 2026-11-30 → 2026-12-01 | 1 %, never changes; AACP reports `Left: Disconnected`; secondary bud state `unknown` | CaseAdv only |
| 2026-12-01 14:08–14:14 | Repeated `KEY_NOT_FOUND` Magic Pairing errors (set ↔ Mac), followed by successful reconnects | — |

Right bud and case: normal throughout (100 % / 99–100 %).

### Preliminary interpretation (to be encoded in the diagnostic engine)

1. **Strong evidence:** since 2026-11-28 the left bud has **never** communicated over its own radio (no `HeadsetAdv`, no `AACPInfo`). Its only sign of life is the case relaying a static "1 %, charging" value for ~3 days.
2. **The case-side charging path worked for the left bud on 2026-11-27** (49 → 100 % in ~70 min). A case contact/charging fault that started afterwards cannot be excluded, but the case is still reading *something* from the left bud.
3. The failure began right after the left bud was last seen at 97 % and then spent a long period outside the case. That pattern is consistent with a **deep discharge followed by failure to recover** (cell protection lockout, a battery that no longer accepts charge, or a bud firmware/power-management hang). **macOS cannot distinguish between a defective cell and a fault in the bud's charging circuitry.**
4. **Pairing errors are a consequence, not the cause:** they appear only on 2026-12-01, three days after the left bud went silent, and later reconnects succeeded.
5. **Replacement-bud / mismatched-set hypothesis is weakened:** the same left bud (same serial number) worked as part of this set on 2026-11-27 — charging, discharging and reporting over AACP in sync with the right bud.
6. **Firmware mismatch cannot be tested from the Mac**: per-bud firmware is not exposed.

## 5. USB-C connection to the Mac (tested, no diagnostic data)

When the AirPods 4 (ANC) case is connected to the Mac with a USB-C cable it enumerates as a USB device
("Wireless Charging Case", Apple vendor ID `0x05AC`, product ID `0x13A0`) with one HID interface:

- a vendor-defined input report (usage page `0xFF00`, report ID 1, 64 bytes, **device → host only**);
- consumer-control keys (play/pause, next, previous).

Output and feature reports are 1 byte (report ID only), so **the host has no command channel** to the case.
A passive listener (non-exclusive `IOHIDManager`, no reports sent) received **no data at all** over 2.5 minutes,
including while the lid was opened/closed and the earbud removed/reinserted.

Conclusion: the USB-C connection provides power only for diagnostic purposes. It cannot be used to read
earbud state, reset the AirPods, or update firmware.
