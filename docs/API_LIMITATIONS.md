# macOS interfaces for AirPods: what works, what does not, and how reliable it is

Verified on macOS 26.5 (Apple Silicon) with AirPods 4 (ANC), December 2026. Apple can change any
undocumented interface in any update. The app reports a source as *unavailable* rather than guessing.

## Interfaces used

| Interface | Adapter | Status | Reliability | Provides |
|---|---|---|---|---|
| `IOBluetoothDevice.pairedDevices()` | `BluetoothAdapter` | Documented API | High | Paired devices, connected flag, device class. AirPods appear as **one** device. No battery data. Needs Bluetooth permission in an app bundle. |
| `system_profiler SPBluetoothDataType -json` | `SystemProfilerAdapter` | Public tool, **undocumented JSON keys** | Medium | Name, address, vendor/product ID, set + case firmware, RSSI, **per-earbud serial numbers**, current battery for parts that are currently published. |
| `IOPSCopyPowerSourcesByType(0x4)` via `dlsym` | `AccessoryPowerSourceAdapter` | **Undocumented function** | Medium–low | Per-part battery (`Part Identifier` Left/Right/Case), `Is Charging`, `Is Charged`. Same data as `pmset -g accps`. The public `IOPSCopyPowerSourcesInfo()` does **not** include accessories. |
| `/usr/bin/log show --style ndjson` | `UnifiedLogAdapter` | Public tool, **undocumented message texts** | Medium–low | Battery history with transport path (`sFL` flags), AACP per-earbud state, in-ear/case state, Magic Pairing results, link disconnections, firmware strings, power-source unpublish events. Retention is limited (about 10 days observed). |

### Log messages parsed

| Process | Message (abbreviated) | Meaning |
|---|---|---|
| `audioaccessoryd` | `Batt L '+1.00%'[ls: …, sFL: 0x2 < CaseAdv >]` | Left at 1 %, `+` = charging, value relayed only by the case |
| `audioaccessoryd` | `AACP battery info: id-4(Left) level-0 state-4(Disconnected) status-1(Good)` | What the primary earbud reports about the left earbud |
| `audioaccessoryd` | `Power source unpublish for battery: Left` | macOS stopped publishing that battery |
| `audioaccessoryd` | `Airpods fw version is 9B47, … PrNm AirPods 4 (ANC)` | Set firmware and marketing name |
| `bluetoothd` | `primary bud state = in case, secondary bud state = unknown` | In-ear / in-case state |
| `bluetoothd` | `Magic pairing completed … status:2, KEY_NOT_FOUND` | iCloud pairing-key handshake result |
| `bluetoothd` | `ACL disconnected: …, reason 10719` | Link disconnection (reason codes are undocumented) |

`sFL` bits: `0x1` HeadsetAdv (earbuds' own advertisement), `0x2` CaseAdv (case advertisement),
`0x4` AACPInfo (control channel).

### Pitfalls found during development

- `secondary connected = No` in AACP "role state" messages is logged at the start of **every**
  connection, including healthy ones. It is not a fault indicator, so the engine ignores it.
- The AACP `status-1(Good)` field stayed "Good" while an earbud was disconnected. It is **not**
  battery health.
- A set lying in a closed case is reported only via `CaseAdv` for *both* earbuds. "Case relay only" is
  meaningful only if the *other* earbud is heard over the radio in the same period. The engine
  checks for exactly that.
- Several firmware strings can appear for one set (`9B47`, `36.2.15`, `4.2.7` were observed). macOS
  does not say which component each belongs to.
- **Other AirPods nearby are logged too.** Battery lines carry a Bluetooth address, but AACP reports
  (`AACP battery info[UUID]`), some battery lines (`AADevice id: UUID`) and firmware lines carry only a
  device UUID. During development a second set (AirPods Pro) connected and its "Left: Charging" was at
  first counted as the inspected set's left earbud. The parser now learns UUID → address from battery
  lines (which contain both) and filters every message type; lines that name no device are dropped.
- In zsh, `log` is a shell builtin. Call `/usr/bin/log`.

## Interfaces tested and rejected

| Interface | Result |
|---|---|
| `ioreg` (IOBluetoothDevice, `BatteryPercent`) | AirPods are not in the IORegistry. Nothing useful. |
| `/Library/Preferences/com.apple.Bluetooth.plist` | Readable, but contains only global settings. |
| `/Library/Bluetooth/` | Protected by macOS privacy controls. Not readable. |
| CoreBluetooth | AirPods' proprietary battery data is not available as standard GATT services. Not used. |
| USB-C connection of the AirPods 4 (ANC) case | Enumerates as a HID device with a device→host-only vendor report. No commands can be sent; no data was received during lid/earbud events. Power only. |

## Not exposed by macOS (for any AirPods)

- Battery **health**, capacity, cycle count, voltage, temperature, charge current
- Per-earbud firmware version
- Model numbers (A30xx); the user can enter them manually
- Charging-contact continuity, the case's charging current per earbud
- Any way to reset AirPods, wake an earbud, or install firmware

**Consequence:** macOS cannot distinguish a defective battery from a fault in the earbud's charging
circuitry, dirty contacts, or earbud firmware that has stopped responding. The engine therefore never
issues a definitive hardware diagnosis. "Suspected hardware failure" always comes with medium
confidence or lower and lists the alternatives.

## Updating the parsers after a macOS change

1. Capture a sample: `/usr/bin/log show --last 1h --style ndjson --predicate '<UnifiedLogAdapter.predicate>' > sample.ndjson`
2. Replace every name, Bluetooth address, serial number and UUID in it.
3. Add the relevant lines to `Tests/DiagnosticsCoreTests/Fixtures/`, adjust the regular expressions in
   `UnifiedLogParser`, and run `swift test`.
