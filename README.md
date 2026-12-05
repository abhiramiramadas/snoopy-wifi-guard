# Snoopy Wi-Fi Guard

A small always-on-top Wi-Fi monitor widget for Windows 10/11, written in PowerShell 5.1 + WinForms.
No installs, no admin rights, everything stays on your PC (nothing is uploaded).

## What it does (so far)
- Corner widget: drag it, it snaps to the nearest screen corner. `Ctrl+Alt+W` shows/hides it.
- Live Wi-Fi signal, name, band/channel, this PC's download/upload, 2-minute traffic graph.
- Finds devices on your network (DHCP listener, ARP poll, ping sweep), lets you name them, flags private MACs.
- New-device popup with a character that bounces to a sound clip. Buttons: "It's mine" and "Block...".

Coming next: speed tests and alerts, DNS Shield, settings window, full test + HTML dashboard.

## Run it
1. Double-click `Start-Floating-Widget.bat`.
2. If nothing appears, double-click `Run-Debug.bat` to see the error, or open `MonitorData\startup-error.txt`.
3. Tray icon, right-click, "Test new-device alert" to preview the popup.

## Your own character and sounds
Put files in `assets/` (they are git-ignored on purpose):
- `<name>.gif` (transparent background works best)
- `<name>-new-device.mp3`, `<name>-slow-wifi.mp3`, `<name>-fast-wifi.mp3` (optional; `.wav` also works)

Alert-specific GIFs are optional: `<name>-new-device.gif`, `<name>-slow-wifi.gif`, `<name>-fast-wifi.gif` (falls back to `<name>.gif`). GIFs with a solid background are shown in a rounded frame.

Characters speak through a thought bubble. Override the text with `assets/<name>-captions.json`:
```json
{ "new-device": "Who is THAT?", "back": "You again?", "slow-wifi": "So slow...", "fast-wifi": "Zoom!" }
```

Then set `"character": "<name>"` in `MonitorData\settings.json` (a Settings window comes in a later part).
Without files, an original built-in dog and generated placeholder sounds are used.
