# Test fixtures — MOCK DATA

Everything in this folder is **synthetic**. Nothing here was captured from a real device.

- `mock_unified_log.ndjson` mimics the *structure* of `log show --style ndjson` messages from
  `audioaccessoryd` and `bluetoothd` (macOS 26.5). All identifiers are fake
  (`AA:BB:CC:DD:EE:xx`, `Test AirPods`, zero UUIDs).
- `mock_system_profiler.json` mimics `system_profiler SPBluetoothDataType -json`, again with fake
  names, addresses and serial numbers.

If Apple changes the log message formats, update these fixtures from a fresh capture, **after replacing
every name, address, serial number and UUID**.
