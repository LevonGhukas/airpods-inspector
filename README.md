# AirPods Inspector

A **read-only** macOS diagnostic tool for AirPods. It collects everything macOS exposes about your
AirPods: per-earbud battery history, *how* each value reached the Mac, Bluetooth link and pairing
events, and firmware. A rule engine then explains what the evidence does and does not show.

It was built to answer questions like *"My left AirPod is stuck at 1 %. Is it the battery, the
charging contacts, pairing, or firmware?"* without guessing, and without pretending macOS can see
things it cannot.

> **This tool does not repair AirPods.** It never pairs, resets, disconnects, updates firmware or
> changes any setting. No Mac app can reset AirPods or wake an earbud that is not communicating; see
> [docs/API_LIMITATIONS.md](docs/API_LIMITATIONS.md). What it *does* do is tell you what is happening,
> guide you through Apple's own recovery steps, and **verify whether each step changed anything**.

Not affiliated with or endorsed by Apple. AirPods is a trademark of Apple Inc.

## What it shows

| View | Contents |
|---|---|
| **Overview** | Overall assessment; cards for left earbud, right earbud and case (battery, charging, radio contact, serial, firmware, status) |
| **Battery Timeline** | Battery history from the unified log (several days), with each point marked by **transport path**; live monitoring every 15–60 s |
| **Diagnostics** | Every finding classified as `HEALTHY`, `WARNING`, `SUSPECTED HARDWARE FAILURE`, `SUSPECTED SOFTWARE/PAIRING ISSUE` or `INSUFFICIENT DATA`, each with evidence, rationale, possible explanations, confidence and next test |
| **Recovery Assistant** | Apple's official steps (charge, clean, reset) plus an extended-charge step; records a baseline before each step and checks afterwards |
| **Contact Test** | Guided 4-step test (both earbuds in → out → only one in): tells whether the case detects the earbud through its charging contacts, and whether the earbud's own radio starts. This separates a contact/case problem from a fault inside the earbud |
| **Clean Slate** | Guided reset of every software layer (forget on Mac, verified; restart the Mac's Bluetooth service via the macOS admin dialog; forget on iPhone; reset and re-pair the AirPods), with before/after measurement and a verdict. Also available as `scripts/clean-slate.sh` |
| **Overnight Watch** | Checks every minute during a long (12–24 h) charge and sends a macOS notification the moment a non-responding earbud is heard over Bluetooth again; keeps the Mac from idle-sleeping while it runs |
| **Data Sources** | Which interfaces worked, how reliable each one is, model-number entry, and the list of things macOS does not expose |

Reports export as **JSON**, **HTML** and **PDF**, with an option to redact device names, Bluetooth
addresses and serial numbers (on by default) so they can be shared, e.g. in a GitHub issue or with
Apple Support.

### The key idea: how a value reached the Mac

macOS logs not only each earbud's battery level but also the path it arrived by:

- `HeadsetAdv` / `AACPInfo`: heard from the earbuds themselves (their Bluetooth advertisement or
  the AACP control channel);
- `CaseAdv`: relayed by the charging case.

An earbud whose values arrive **only via `CaseAdv`** while the other earbud is heard normally is
physically detected by the case but is **not communicating over Bluetooth**. That distinction is often
more informative than the percentage itself.

## Requirements

- macOS 14 Sonoma or later (developed and tested on macOS 26.5, Apple Silicon)
- Swift 6 toolchain: Xcode 16+ or the matching Command Line Tools
- An administrator account, so that `log show` can read the system log without `sudo`
  (tested on an admin account; behaviour for standard accounts is untested)
- Tested with AirPods 4 (ANC). Other AirPods models that report through the same macOS services are
  expected to work, but have not been verified.

## Install and run

```bash
git clone https://github.com/LevonGhukas/airpods-inspector.git
cd airpods-inspector

# Option A: run directly
swift run AirPodsInspector

# Option B: build a .app bundle
./scripts/make-app.sh
open "build/AirPods Inspector.app"
```

The bundle is signed ad hoc, not notarized. If you copy it to another Mac, macOS will block the first
launch: right-click the app → **Open**, or allow it under *System Settings › Privacy & Security*.
On first launch macOS asks for **Bluetooth** permission (used only to list paired devices).

### Command line

```bash
swift run airpods-inspector-cli --hours 72
swift run airpods-inspector-cli --hours 144 --models A3056,A3055,A3059 \
    --json report.json --html report.html --redact --verbose
```

If the Mac knows several AirPods sets, the app shows an **Inspecting:** picker in the toolbar (the choice is
remembered), and the CLI takes `--device <Bluetooth address>`. Batteries and log events of other sets are
filtered out.

`--earbud-status left` prints machine-readable `key=value` lines (`radio=heard|not-heard|no-data`,
`aacp_state=…`) with exit code 0 (heard), 3 (paired, not heard) or 4 (not paired).

## Clean slate: rule out software and pairing causes

```bash
./scripts/clean-slate.sh left
```

Also available in the app (**Clean Slate** section). A guided, interactive script that resets every software layer between your AirPods and your devices,
measuring the earbud **before and after**:

1. records a "before" report;
2. you forget the AirPods on this Mac (it opens System Settings and **verifies** they are gone);
3. restarts the Mac's Bluetooth service (`sudo pkill bluetoothd`; all Bluetooth devices reconnect by themselves);
4. you forget the AirPods on your iPhone/iPad and restart the iPhone;
5. you reset the AirPods with the case (Apple's steps; the script records what the light did);
6. you pair them again;
7. checks whether the earbud is heard over Bluetooth, and writes a verdict plus before/after reports to `clean-slate-<time>/`.

If the earbud is still silent after all of this, a software or pairing cause is ruled out as far as a user
can rule it out, and a hardware fault inside the earbud is strongly indicated. Every step that changes
something asks first; the script refuses to run non-interactively. It never deletes Bluetooth preference
files, touches other devices' pairings, or sends anything to the AirPods.

## Using it to investigate a faulty earbud

1. Open the case lid next to the Mac and press **Refresh** (⌘R).
2. Read **Diagnostics**. Pay particular attention to findings about radio silence, a battery stuck
   near empty, and the last time the earbud charged normally.
3. Open **Recovery Assistant**, pick the earbud, and work through the steps. Press **Start** before a
   step and **Check** after it. *"Earbud is communicating again"* means its radio was heard; *"No change"*
   means macOS saw exactly the same thing as before.
4. If nothing changes, export the report and contact Apple Support. Apple can run diagnostics that
   macOS cannot, and replaces single earbuds.

## Privacy

- Everything runs locally. Nothing is uploaded anywhere.
- The log query uses a narrow predicate that only matches specific AirPods-related messages from
  `audioaccessoryd` and `bluetoothd`; unrelated log content is never read into the app.
- Exports can be redacted. Exported reports are git-ignored by default (`airpods-report-*`).

## Architecture

```
Sources/
  DiagnosticsCore/        library, fully unit-tested
    Models/               value types (Component, BatteryReading, Finding, …)
    Parsing/              pure parsers: unified log (ndjson), system_profiler JSON, power sources, model catalog
    Adapters/             the only code that does I/O; one adapter per interface, each read-only
    Engine/               rule-based diagnostic engine (one type per rule)
    Recovery/             recovery steps + before/after verification
    Export/               report model, JSON/HTML rendering, redaction
  AirPodsInspector/       SwiftUI app (macOS 14+, Swift Charts)
  AirPodsInspectorCLI/    command-line front end
Tests/DiagnosticsCoreTests/   XCTest; synthetic fixtures only (see Fixtures/README.md)
docs/                     API limitations and the original investigation
```

Undocumented interfaces are isolated in their own adapters (`UnifiedLogAdapter`,
`AccessoryPowerSourceAdapter`) and labelled in the UI and in every report. When one stops working
after a macOS update, the app reports that source as unavailable instead of failing or inventing values.

## Tests

```bash
swift test
```

All test data is synthetic and labelled as mock. Tests cover battery parsing, device
identification, model matching, anomaly detection, classification, missing telemetry, recovery
verification, redaction and export.

## Contributing

Issues and pull requests are welcome, especially **log samples from other AirPods models and macOS
versions**. Before sharing any log excerpt, replace every device name, Bluetooth address, serial
number and UUID, then add it as a fixture.

## License

[MIT](LICENSE)
