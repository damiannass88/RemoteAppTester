# Security and privacy — RemoteAppTester

🌐 **English** · [Polski](../SECURITY.md)

> Decisions S1–S10: [PROJECT_ASSUMPTIONS.md](../PROJECT_ASSUMPTIONS.md), section 7 (PL). The detailed
> architecture and reasoning behind the transport layer (inherited from RemoteDevelopment, where it was
> verified end to end, including with a real phone): [architektura-remote-build.md](../architektura-remote-build.md),
> section 6 (PL). To report a vulnerability: [.github/SECURITY.md](../../.github/SECURITY.md).

## Threat model

| Threat | Protection | Status |
|---|---|---|
| Compromised Tailscale account / ACL mistake | TLS with a certificate pinned at pairing, independent of Tailscale | works |
| Replay attack | HMAC with nonce + timestamp, ~60 s window, nonce memory per device | works |
| The phone sends a shell command / path | the contract has no such fields; only `project_id`, `build_id` and a variant name from the host's list; commands only from the database | works |
| **An AI agent / the repository changes the build commands** | commands ONLY in the encrypted database (SQLite3MultipleCiphers, key in DPAPI); `REMOTEAPPTESTER.md` in the folder is only a proposal, applied after explicit approval in the app (shown next to the current commands); strict block validation | works |
| **An AI agent approves its own proposal** | approval only in the app window or an interactive terminal (`rt pr import` refuses without a console, e.g. `echo t \| rt pr import`); the guidelines in REMOTEAPPTESTER.md tell agents this is the human's decision | works |
| **A copy of the program without database encryption** | startup checks that SQLite3MultipleCiphers is present and refuses to run without it (no plain database is ever created) | works |
| **Manual/hidden database change** | database pages are encrypted and authenticated: modifying the file = open error; other Windows accounts cannot read the key (DPAPI) | works |
| **Fake local trigger from another process** | channel only on `127.0.0.1` + token in SecretStore (constant-time comparison); browser requests (`Origin`) rejected; only known projects; worst case = a build of a configured folder (queue, debounce) | works |
| **Automatic install of something unexpected** | only paired, non-revoked devices from `deliver.devices`; the artifact can be downloaded only by the requester or a recipient; SHA-256 in the authenticated channel; a changed `applicationId` = the user is asked; Android enforces signature match on update; `install: auto` is a deliberate choice in the project file | works |
| MITM replaces the APK | the whole channel is authenticated (TLS pinning + HMAC); SHA-256 as an integrity check inside it | works |
| Path traversal through `project_id` / the build output pattern | `project_id` is random and mapped in the database to a deliberately assigned folder; the output pattern is relative, without `..`, and the result is checked after resolving links (it must lie inside the folder) | works |
| A pairing code seen or stolen | one-time code valid for 1 hour; the phone immediately exchanges it for its own secret and the old one stops working; secret rotation every 30 days; copying the link shows a warning and clears the clipboard after 2 min | works |
| A secret in the build log | redaction: assignments and flags with passwords/tokens, credentials in URLs, Bearer headers, known token formats, private keys, the user name in paths; it is a pattern filter, not a guarantee | works |
| Phone backup | `allowBackup=false` and extraction rules: app data does not go to the cloud or to a new phone | works |
| AI agent on the same account | DPAPI encryption does not protect against a program running as the same user; the "signal only" boundary is then an agreement, not a barrier. Recommendation: agent and build in a sandbox (Info tab) | accepted risk |
| A build runs code from the repository | Gradle and other tools run project scripts; the build runs in the same environment as the agent | accepted risk |
| Lost phone | Keystore, app lock (fingerprint/PIN at start and after background), biometrics/PIN before sensitive actions, revoking a single device with `remoteapptester revoke` | works |
| Another user / malware on the host reads secrets | Windows DPAPI; on Linux a `0600` file of the `remoteapptester` user; never plaintext | works |
| Brute force / DoS | per-device rate limiting, lockout per source address, one build at a time, kill switch | works |
| Secrets leaking in build logs | redaction of `*_KEY`/`*_TOKEN`/`*_PASSWORD`/`*_SECRET` patterns before sending to the phone | works |
| Phone A sees phone B's builds/logs | the stream goes only to the requester; `GetBuildStatus`/`CancelBuild` check `device_id` | works |
| Adding a new device remotely | pairing only locally in the host's terminal or window; no pairing RPC | works |
| Exposing a production key | only a development/test key in this pipeline | policy |
| Host reachable from the internet | bind only to the Tailscale address; no address = no start (never a fallback to `0.0.0.0`); the installer opens no ports | works |
| An AI agent (or anything in the folder) sends a signal | the signal is a `.remoteapptester-signal` file in the project folder, with no token and no database access; only "there are changes", `build: true/false` and a note (≤ 300 characters, one line, no control or bidirectional characters) are read from it; links and files > 4 KB are rejected unread; a build happens only when the project option "Agent signal starts a build" is on, not while paused, always with the database commands; repeated signals do not multiply builds (queue deduplication) | works |
| The phone changes project options | `UpdateProjectOptions` (HMAC like every RPC) changes only: install mode, launching, agent signal and deliveries to THIS phone; it does not change commands or "building from the phone"; every change goes to the audit log | works |
| A revoked phone keeps reconnecting | a known, revoked `device_id` does not count towards the address lockout (otherwise it would block forever, even after re-pairing); its own request limit, one log entry per 5 min; an active phone passes the address lockout, but its bad signatures block its own identifier | works |
| A forged delta base | the phone sends only the SHA-256 of its installed version; the host looks for it only among builds of the same project; the phone checks the checksum of the transferred file and of the assembled APK against the build's checksum, so a different APK than the one built cannot pass | works |
| Private data leaking to the phone | the phone gets: folder name, type, progress, redacted log, the artifact; no disk paths or user names | works |

## Web preview (0.8): HTTPS, secrets, screenshots

Assessment of the 0.8.0 changes. The rule does not change: the preview is reachable only inside your
Tailscale network, and every visit needs a one-time token from an authenticated RPC (then an HttpOnly cookie).

| Change | Risk | Protection / decision | Status |
|---|---|---|---|
| HTTPS through `tailscale serve` (MagicDNS name, Let's Encrypt certificate from Tailscale) | the page is reachable by other devices in the tailnet | `serve`, never `funnel`, so the address stays inside the tailnet; the preview token and cookie still apply; the app server listens only on `127.0.0.1`; `rt acl` rules let only phones reach the preview ports | done |
| Turning on HTTPS Certificates in Tailscale | the computer and tailnet name (e.g. `agents-vps.tail2ff74a.ts.net`) goes into the public Certificate Transparency log | it is a name, not access, because the address works only inside the tailnet. Do not give the computer a name that reveals anything confidential. The user's decision (Tailscale admin console) | accepted risk |
| `tailscale set --operator=remoteapptester` | the service user can change this computer's Tailscale settings (`serve`, and `funnel` if the tailnet policy has the `funnel` attribute). A compromised service account could expose a port to the internet | RemoteAppTester sets only `serve` on its own preview ports and removes it when the preview stops. `rt acl` rules have no `funnel` attribute; if your policy has it (the default policy of new tailnets does), remove it unless you use Funnel. A person sets this once (`sudo` or `install.sh --preview-https`) | accepted risk |
| Fallback without Tailscale HTTPS | no secure context for some APIs | the computer's certificate is checked against the pairing fingerprint (as before); "Open in Chrome" is hidden then (Chrome does not know that certificate) | done |
| `RAT_PUBLIC_URL` / `RAT_PUBLIC_HOST` for the app | none (address without the token) | the token never goes into variables or the status (`public_url` has no token) | done |
| A fixed port per project | cookies and passkeys shared between projects on the same host (same RP ID / host, different ports) | cookies do not separate ports, so projects on one host can see each other's cookies unless they use the `__Host-` prefix. The preview cookie is HttpOnly, has its own name for each preview and never reaches the app. Test accounts across projects are an accepted trade-off | accepted risk |
| Preview variables (`rt env`) | a secret in the repository, a log or the status | values in `<data>/preview-env/<id>.env` (folder 700, file 600, owned by the service user); the agent's request goes through `.remoteapptester-env` (mode 640, service group), which RemoteAppTester deletes within ~3 s and replaces with names only; values of 4+ characters are replaced with `***` in the preview log and reports; the operations log stores names only; names that change how processes start are refused (`PATH`, `LD_*`, `DYLD_*`, `BASH_ENV`, `PORT`, `RAT_*`…) | done |
| The agent and secrets | the agent (and any project code) can read the variables, because the app gets them at startup and the agent edits its code | `rt env` protects against commits and log leaks, not against the agent. Store test data only (a separate database, test keys) | accepted risk |
| `.git/info/exclude` | none (local change, no commits) | patterns are only appended; links are skipped; the project's `.gitignore` is untouched | done |
| Screenshot in a report | the image can show data from the page under test; a forged file | only the bug button takes it, and attaching can be switched off in the report dialog; the host accepts PNG/JPEG only (header check), ≤ 6 MB, saves it under its own name (date) in `.remoteapptester-feedback/`, refuses links, keeps the last 30; the file stays out of git | done |
| Messages from the page to the app (pull to refresh) | the page under test calls the `RtPreview` channel | the channel understands only `pull:<number>` and `release:<number>`; worst case: the same page reloads | done |
| Location and camera for the page | the page under test asks for phone data | first a RemoteAppTester dialog showing the page address, then the Android permission (asked only then); the permission is for that page only and is not remembered; the microphone is always refused | done |
| "Open in Chrome" | the address with the token ends up in Chrome history | the token works only inside the tailnet and only while this preview runs (a new start = a new token) | accepted risk |

## Receive mode on Windows (0.9)

A Windows computer in receive mode connects to a server (e.g. a VPS) like a phone. The principle does
not change: the server is the only source of commands; the receiver only names project identifiers.

| Change | Risk | Protection / decision | Status |
|---|---|---|---|
| A new kind of gRPC client | a weaker channel than on the phone | the same protocol: TLS with the certificate pinned to the fingerprint from the pairing link (a different certificate = connection stopped with a message, no "trust anyway") and HMAC with nonce/timestamp on every request; all RPCs go through one class that always signs | works |
| Pairing data on the Windows disk | theft of the secret or a swapped certificate fingerprint | address, secret and fingerprint in a single `receiver/server.bin` file protected with DPAPI (Windows account), like the host secrets; the single-use code from the link is swapped for an own secret immediately (`RotateSecret`), then every 30 days; only a successful swap saves the pairing | works |
| Retrying after rejection | address lockout on the server, log noise | after `unauthenticated` or a changed certificate the app stops retrying and waits for a new pairing or "Reconnect" | works |
| Local preview tunnel (when the server has no Tailscale HTTPS) | another program on this computer connects to the tunnel; an impostor server | the tunnel listens on loopback only (127.0.0.1 and ::1) on a random port and on the other side accepts ONLY the pairing certificate; the page still needs the preview token (HttpOnly cookie). A local program of the same user could use the tunnel only with the token; the Windows account is the trust boundary | accepted risk |
| Address with the token in the default browser | token in the browser history | like "Open in Chrome" on the phone: the token works only inside the tailnet and only while this preview runs | accepted risk |
| APK installer on Windows | a swapped or damaged installer reaches the emulator/phone | downloaded over the same authenticated channel, SHA-256 of the whole file from the last chunk; a mismatch deletes the file; `adb install -r` only from a file that passed the check; installers only in the data folder (the last 3 per project) | works |
| Opening pages automatically | a page opens without a click after an agent signal | it is the page of the project under test from the server, which the agent can change anyway; the option can be turned off; new tabs only with a separate option (at most every 15 s) | accepted risk |
| `rt acl --from` | a broader access rule | lets the named device in only on the service port and preview ports, like phones; no `funnel` | works |
| Single instance in receive mode | another program asks to show the window | a socket on 127.0.0.1:47058 understands only the "show window" request; it runs nothing else | works |

## Checklist

### Network and transport

- [x] Bind only to the Tailscale interface address (`host/lib/net/tailscale_interface.dart`).
- [x] TLS with a self-signed certificate generated on first start; its SHA-256 fingerprint is in the
      QR code; the phone rejects any other certificate (`CertificatePinningException`); pairing URIs
      without `cert_fp` are rejected.
- [x] HMAC-SHA256(pairing_secret, method‖payload‖timestamp‖nonce) in gRPC metadata on every request;
      all phone calls go through `AgentClient`, so the signature cannot be skipped.
- [ ] **Tailscale ACL**: for each host, grant only the phone(s) → host on the service port
      (default `tcp:47051`) and the website preview ports (default `tcp:47100-47109`), everything
      else denied. `rt acl` / the "Generate JSON for Tailscale" button
      prepares the policy.
- [ ] **Windows Firewall**: an inbound rule for the service port, narrowed to the phone's tailnet
      address (a separate layer from the ACL; without it Windows silently blocks the phone).
      `remoteapptester doctor` checks that it exists. Command (PowerShell as administrator):
      ```powershell
      New-NetFirewallRule -DisplayName "RemoteAppTester (gRPC 47051 - phone only)" `
        -Direction Inbound -Protocol TCP -LocalPort 47051 `
        -RemoteAddress <phone-tailnet-address> -Action Allow -Profile Private -Enabled True
      ```
- [x] Reconnecting in the app (keepalive 25 s, host heartbeat 20 s, drop after 70 s of silence,
      backoff 1–30 s), always over the same TLS pinning + HMAC channel, with no fallback.
      Verified with the test client `host/tool/e2e_delivery.dart` (wrong certificate and missing
      HMAC rejected).

### Host

- [x] Process as a regular user (Windows) / a dedicated `remoteapptester` user without sudo (Linux);
      hardened systemd service (`NoNewPrivileges`, `ProtectSystem=strict`, `ProtectHome`, `PrivateTmp`).
- [x] Secrets in `SecretStore` (DPAPI / `0600`), migration of old plaintext files.
- [x] Build commands only from the encrypted database (editor in the app / approved proposal from
      `REMOTEAPPTESTER.md`); each step in a separate script in the data folder; cancelling kills the
      whole process tree.
- [x] Only explicitly assigned projects (database); the output pattern cannot leave the folder (tests).
- [x] Log redaction (`host/lib/build/log_redactor.dart`).
- [x] Operation log with `device_id` (audit, local).
- [x] Database encryption + test: no commands in the file as plain text, a different key = error (`test/project_store_test.dart`).
- [x] Proposals from `REMOTEAPPTESTER.md` are never applied without approval; strict block validation (tests).
- [x] Local trigger channel with a token + tests: missing/wrong token, `Origin`, unknown folder,
      `triggers.local`, kill switch, the method always from the host (`test/control_server_test.dart`).
- [x] Artifact access only for the requester, the delivery recipients and the phones in the project options (tests).
- [ ] A permanent debug key on the host, outside the project folders (Phase 4).

### Android app

- [x] `device_id`, `pairing_secret`, certificate fingerprint in the Keystore (`flutter_secure_storage`).
- [x] App lock: fingerprint/PIN at start and after the background timeout; turning it off or making it
      weaker requires confirmation (`app_lock.dart`).
- [x] Biometrics/PIN before starting a build and before installing (`sensitive_action_gate.dart`).
- [x] SHA-256 and `applicationId` before installing; installing through `PackageInstaller`, without
      root or ADB.
- [x] The downloaded APK in the private `cacheDir`, no storage permissions.
- [x] Biometrics policy for deliveries (`install: auto` without, `ask`/package change/manual build with).
- [x] `UPDATE_PACKAGES_WITHOUT_USER_ACTION` + `USER_ACTION_NOT_REQUIRED`: works only for updates of
      packages installed by RemoteAppTester; no attempts to bypass Play Protect or background launch limits.
- [ ] Test on a real phone (update without a window, launch after install).

## Verification with a real phone (after every change to the network → install path)

1. Host: `remoteapptester doctor`: everything `[OK]` (including Tailscale and the firewall on Windows).
2. Phone: Tailscale connected; in RemoteAppTester scan the code from `remoteapptester pair "name"`.
3. Build from the phone → download → install → launch.
4. Change networks during a build and during a transfer (Wi-Fi → LTE): the build continues and the
   transfer resumes where it stopped.
5. `remoteapptester revoke <device_id>` → the next request from the phone is rejected.
