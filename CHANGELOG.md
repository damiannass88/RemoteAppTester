# RemoteAppTester changelog

🌐 **English** · [Polski](CHANGELOG.pl.md)

Older versions: [docs/IMPLEMENTATION_PLAN.md](docs/IMPLEMENTATION_PLAN.md) (in Polish).

## 0.8.1 — new icon

**Updating** (data, assigned projects and paired phones are kept):

- Linux / VPS, one command:
  ```sh
  curl -fsSLO https://github.com/damiannass88/RemoteAppTester/releases/download/v0.8.1/RemoteAppTester-linux-0.8.1.tar.gz && tar xzf RemoteAppTester-linux-0.8.1.tar.gz && sudo bash RemoteAppTester-linux-0.8.1/install.sh --no-pair
  ```
- Windows: extract the new package and run `install.cmd`.
- Phone: install the new `.apk` over the old one (same signing key, no uninstall needed).

### Changed

- **New icon:** a navy RT monogram on a gold background. On the phone (legacy, adaptive and
  monochrome for Android 13+ themed icons), on Windows (window, `.exe`, tray) and in the README.
- `tool/icons/make_icons.py` builds every size from a single image,
  `tool/icons/source/icon-full.png`: it extracts the letters and a letter-free background for the
  adaptive icon by itself. `docs/assets/icon.svg` removed.

## 0.8.0 — web preview over HTTPS, secrets outside the repository, a browser-like toolbar

**Updating** (data, assigned projects and paired phones are kept):

- Linux / VPS, one command:
  ```sh
  curl -fsSLO https://github.com/damiannass88/RemoteAppTester/releases/download/v0.8.0/RemoteAppTester-linux-0.8.0.tar.gz && tar xzf RemoteAppTester-linux-0.8.0.tar.gz && sudo bash RemoteAppTester-linux-0.8.0/install.sh --no-pair --preview-https
  ```
  (`--preview-https` makes the service user a Tailscale operator once, see below; without it the
  preview works as before).
- Windows: extract the new package and run `install.cmd`.
- Phone: install the new `.apk` over the old one.

### Fixed

1. **False "Compilation failed (0 errors)" in the ASP.NET preview.** During a restart the old
   `dotnet watch` still printed "Application is shutting down… Exited… Waiting for a file to
   change", and RemoteAppTester took it for a build error of the new server. Now:
   - lines from the old server (after a restart) go to the log but do not change the preview state;
   - "Waiting for a file to change" without `error CS…`/`RZ…`/`MSB…` lines means the app exited,
     not that the build failed. RemoteAppTester starts it again on its own (up to 2 times in a
     row). `failed` is reported only for real build errors, or when the app keeps aborting at
     startup (for example an exception, visible in `log_tail`).
2. **"Code changed — compiling again…" reported as `state=failed`.** That transient message could
   become the result when the preview ended at the same moment. The final message is now set
   before the preview ends, and `--wait` waits for the result of the new build.
3. **Exit code 4 with `state=done` in a web preview.** Code 4 ("nobody received the version") now
   applies only to APK installers (`rt sg --build` in an Android project and `rt push`). A web
   preview delivers nothing: the page always shows the current code, so `rt sg --build --wait`
   returns 0 when the page works. `rt st --json` always has a `devices` field. For a preview it
   lists the phones with the preview open, which received "reload"; an empty list means nobody is
   looking at the page right now. New fields: `public_url` (address without the token) and `https`.
   The codes are documented in `REMOTEAPPTESTER.md`, `rt push --help` and [docs/en/AI_AGENTS.md](docs/en/AI_AGENTS.md).
4. **Two previews open at once logged each other out.** Previews under one host name shared the
   session cookie, and cookies do not separate ports. Each preview now has its own cookie name.

### New

5. **Web preview over HTTPS under the MagicDNS name.** When Tailscale allows it, the preview is at
   `https://<computer>.<tailnet>.ts.net:<port>` with a regular Tailscale certificate (`tailscale serve`,
   only inside your Tailscale network, never `funnel`). Secure context, geolocation, service workers
   and `Secure` cookies work, and in Chrome so do passkeys/WebAuthn (RP ID = the computer name) and
   the Contact Picker. Each project keeps **a fixed port**, so its origin stays the same.
   - The app gets `RAT_PUBLIC_URL`, `RAT_PUBLIC_ORIGIN`, `RAT_PUBLIC_HOST`, `RAT_PUBLIC_PORT` and
     `RAT_PUBLIC_HTTPS_TRUSTED` at startup, so it can set its origin and passkey domain (e.g.
     `EK_PUBLIC_URL=$RAT_PUBLIC_URL`, `EK_PASSKEY_DOMAIN=$RAT_PUBLIC_HOST`). ASP.NET also gets
     `ASPNETCORE_FORWARDEDHEADERS_ENABLED=true`, so it sees the https scheme from the proxy.
   - **Turn on once:** in the Tailscale admin console (login.tailscale.com → **DNS**) **MagicDNS** and
     **HTTPS Certificates**. On Linux also `sudo tailscale set --operator=remoteapptester` (or the
     installer with `--preview-https`). The agent still only uses `rt sg`.
   - `rt dr` checks both. Without them the preview works as before, with the computer's certificate
     checked against the pairing fingerprint, and the preview log says why and what to do.
6. **Preview environment variables outside the repository:** `rt env set KEY=value`, `rt env unset KEY`,
   `rt env` (names only). No sudo, so the agent can use it too. Values go to
   `<RemoteAppTester data>/preview-env/<project>.env` (Linux: `/var/lib/remoteapptester`, folder 700,
   file 600) and are injected when the preview starts; a running preview restarts. They never appear
   in the preview log (replaced with `***`), the status, the operations log or the project folder.
   `rt env set KEY` without `=` reads the value from standard input without echo, so it stays out of
   the shell history. No more `launchSettings.json` and `git update-index --skip-worktree`.
7. **RemoteAppTester files kept out of git automatically.** `.remoteapptester-*` (signal, status,
   installer, reports, screenshots, `rt env`) and `REMOTEAPPTESTER.md` are added to `.git/info/exclude`
   (worktrees included). The project's `.gitignore` is not touched.
8. **A screenshot in phone reports.** The bug button captures the visible page. The report dialog
   shows a thumbnail and an "Attach a screenshot" box. The image goes to
   `.remoteapptester-feedback/<date>.png`, linked from the entry in `.remoteapptester-feedback.md`.
   The host accepts only PNG/JPEG up to 6 MB and keeps the last 30 screenshots.

### Phone: a preview that works like a browser

- **Pull the page down to reload it**, as in Chrome. It also works in scrolling containers, and pages
  that handle dragging themselves (maps, drawing) are left alone.
- Bottom bar: **back, forward, reload** (stop while loading), **phone / desktop view** and the
  **server log**, with a red dot when the build fails.
- Top: the project name and **the page address with a padlock**. Tapping it shows the connection
  details, "Copy address" and "Open in Chrome". The bug button is the report for the agent, and the
  ⋮ menu has described items: "Restart the server" (full build) and "Stop preview".
- A server restart after the agent's changes and a build error show on a slim strip above the page,
  and the page stays on screen.
- **Open in Chrome** opens the current page in a Chrome tab (passkeys, Contact Picker, the full browser).
- A page can ask for **location** (RemoteAppTester asks first and shows the page address, then
  Android) and the **camera**. The permission applies only to that page, and the microphone is not shared.

### New icons

A phone with a green "install" arrow and signal waves (the new version arrives remotely over
Tailscale), in the project colours. Android gets an adaptive icon with a monochrome layer (themed
icons on Android 13+); Windows gets the window and tray icons. Source: `tool/icons/make_icons.py`,
`docs/assets/icon.svg`.

### Security

Every change is assessed in [docs/en/SECURITY.md](docs/en/SECURITY.md#web-preview-08-https-secrets-screenshots).
In short: HTTPS stays inside Tailscale, the preview token works as before, and secrets stay out of
the repository and the logs. Two things are deliberate trade-offs: the computer name appears in the
public certificate log (Certificate Transparency), and a Tailscale operator can change this
computer's `serve` settings.
