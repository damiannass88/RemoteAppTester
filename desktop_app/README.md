# desktop_app/ — RemoteAppTester for Windows (windowed app)

🌐 **English** · [Polski](README.pl.md)

Flutter for Windows. It runs the host core (`../host`, `HostRuntime`) in its own process: the
encrypted project database, parallel builds, deliveries and the server for phones (Tailscale), plus
the local `127.0.0.1` channel for `rt b`.

Two working modes (chosen on first start, switched in Settings → Working mode, `mode` in
`config/ui.json`):

- **host**: the computer builds (everything above);
- **receive**: the computer connects to a RemoteAppTester server (e.g. a VPS) like a phone, without
  `HostRuntime`: it opens web pages in the default browser (through a pinned-TLS loopback tunnel when
  the server has no Tailscale HTTPS), downloads Android installers and installs them with `adb`.

```
lib/
├── main.dart            # startup: data folder, mode, single instance, tray, window (--minimized at autostart)
├── app_mode.dart        # working mode and receive-mode options (config/ui.json)
├── app_controller.dart  # app state on top of HostRuntime (projects, live builds, agent proposals)
├── receiver/            # receive mode
│   ├── server_pairing.dart      # pairing link + DPAPI-protected pairing data
│   ├── server_client.dart       # gRPC client: pinned TLS + HMAC (like the phone)
│   ├── receiver_controller.dart # projects, previews, builds, deliveries, adb
│   ├── preview_tunnel.dart      # localhost → TLS tunnel with the pairing certificate
│   ├── adb.dart                 # finding adb, devices, adb install
│   └── ui/                      # pairing, apps from the server, settings, status bar
└── ui/
    ├── mode_choice_page.dart # first start: mode choice; mode section in settings
    ├── home_page.dart       # navigation + status bar (Tailscale, builds, phones online)
    ├── projects_page.dart   # project list, adding (existing / empty / Flutter)
    ├── project_detail.dart  # Build: variant, Build and send, phones, live log, history
    ├── commands_tab.dart    # command editor + proposals from REMOTEAPPTESTER.md
    ├── options_tab.dart     # project options (install, launch, phones, triggers)
    ├── phones_page.dart     # QR pairing, online state, revoking
    ├── tailscale_policy_dialog.dart  # Tailscale ACL generator (phones, servers, receive-mode computers)
    └── settings_page.dart   # autostart, parallel builds, pause, diagnostics
```

Development run: `flutter run -d windows`. Needs Windows Developer Mode (native plugins:
`window_manager`, `tray_manager`, `file_selector`).
Data: `%LOCALAPPDATA%\RemoteAppTester` (or `REMOTEAPPTESTER_HOME`).
