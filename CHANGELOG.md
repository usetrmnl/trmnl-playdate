# Changelog

## 0.3.0

- Each install generates its own device ID (a random, locally administered MAC address) on first launch and
  keeps it in the datastore. `Config.deviceId` is now an optional override.
- The setup screen shows the device ID from first launch, and stays up when setup
  fails, retrying on its own.
- A `config.json` in the app's data folder can point the app at another server
  (`{"server": "http://192.168.1.20:2300"}`). API keys are now saved per server.
- New "keep awake" system menu item; turn it off to let the Playdate auto-lock.
- No longer sends an `FW-Version` header.
- Sends the real battery voltage (`Battery-Voltage`) and no longer sends a made-up RSSI.

## 0.2.0 and earlier

- Not recorded here.
