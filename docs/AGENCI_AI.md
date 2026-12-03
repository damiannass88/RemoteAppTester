# RemoteAppTester dla agentów AI

🌐 [English](en/AI_AGENTS.md) · **Polski**

Instrukcja dla agenta AI (Claude Code, Codex, Cursor i innych), który pracuje w folderze projektu
przypisanym do RemoteAppTestera, na serwerze Linux/VPS albo na Windows. Każdy taki folder ma
też `REMOTEAPPTESTER.md`, a CLAUDE.md i AGENTS.md mają w nim krótką wskazówkę.

## Zasada działania

Agent nie ma dostępu do RemoteAppTestera: nie widzi bazy, kluczy, tokenu ani połączenia z
telefonem, i nie potrzebuje `sudo`. Porozumiewa się z RemoteAppTesterem wyłącznie przez pliki
w folderze projektu:

| Plik | Kto pisze | Po co |
|---|---|---|
| `.remoteapptester-signal` | agent (`rt sg`, `rt push`) | zlecenie: notatka, prośba o build albo gotowa instalka |
| `.remoteapptester-status.json` | RemoteAppTester | wynik ostatniego zlecenia |
| `.remoteapptester-push.apk` | `rt push` | kopia instalki spoza folderu projektu |
| `.remoteapptester-feedback.md`, `.remoteapptester-feedback/` | RemoteAppTester | zgłoszenia z podglądu stron na telefonie (opis, adres, konsola, log serwera, zrzut ekranu) |
| `.remoteapptester-env` | agent (`rt env`) / RemoteAppTester | prośba o zmianę zmiennych podglądu; potem same nazwy zmiennych |

RemoteAppTester sam dopisuje te pliki (`.remoteapptester-*`) i `REMOTEAPPTESTER.md` do
`.git/info/exclude`, więc nie pojawiają się w `git status`, a `.gitignore` projektu zostaje bez zmian.

Usługa RemoteAppTester sprawdza foldery co około 3 sekundy. Gdy znajdzie zlecenie, przywraca
wzór pliku sygnału, wykonuje zlecenie (jeśli pozwalają na to opcje projektu) i zapisuje wynik.
Telefon dostaje nową wersję przez Tailscale. Instalacja przebiega tak, jak ustawiono w opcjach
projektu: `ask` (telefon pyta), `auto` albo `off`.

## Dwa sposoby dostarczenia aplikacji

**1. RemoteAppTester buduje** zatwierdzonymi komendami z bazy (agent może je tylko
zaproponować w `REMOTEAPPTESTER.md`, a zatwierdza człowiek):

```sh
rt sg -m "Dodano ekran logowania" --build --wait --json
```

**2. Agent buduje sam** i wysyła gotowy plik APK:

```sh
flutter build apk --debug --target-platform android-arm64
rt push build/app/outputs/flutter-apk/app-debug.apk -m "Dodano ekran logowania" --wait --json
```

- Bez ścieżki `rt push` wysyła najnowszy `build/**/*.apk` z projektu.
- Plik spoza folderu projektu jest kopiowany do `.remoteapptester-push.apk`.
- Przyjmowany jest tylko podpisany plik `.apk` (nagłówek ZIP, bez `unsigned` w nazwie, do 1 GB),
  który leży w folderze projektu, także po rozwiązaniu dowiązań.
- Musi być włączona opcja projektu „Agent AI może wysłać własną instalkę” (domyślnie jest).
  Zmienia się ją poleceniem `sudo rt o <projekt> --agent-push on|off` albo w oknie aplikacji.
- `--installed` czeka też, aż każdy telefon potwierdzi, że obsłużył dostawę.

## Wynik i kody wyjścia

`--wait` czeka na wynik, `--timeout <s>` zmienia limit (domyślnie 600 s dla `push` i 3600 s dla
`sg --build`). `--json` wypisuje jedną linię JSON. Wynik można też odczytać później: `rt st --json`.

| Kod | Znaczenie | Co zrobić |
|---|---|---|
| 0 | wysłane na telefon(y); z `--installed` także potwierdzone | poprosić użytkownika o test |
| 1 | odrzucone albo build nieudany | przeczytać `message` i `log_tail`, poprawić, ponowić |
| 2 | przekroczony czas | sprawdzić później: `rt st` |
| 3 | RemoteAppTester nie odebrał sygnału | usługa nie działa: powiedzieć użytkownikowi |
| 4 | tylko instalki APK: gotowe, ale żaden telefon nie dostał wersji (`devices` puste) | instalacja `off` albo brak wybranych telefonów: powiedzieć użytkownikowi |
| 64 | złe użycie polecenia | `rt push --help` |

`devices` jest zawsze w wyniku. Przy instalce to telefony, które dostały wersję (`handled` =
potwierdziły instalację).

## Aplikacje web (podgląd na telefonie)

W projekcie web (ASP.NET, Node, PHP…) `rt sg -m "…" --build --wait --json` uruchamia albo restartuje
podgląd i czeka, aż strona odpowie (`action: preview`). Kody: **0** strona działa, **1** błąd
kompilacji albo startu (`log_tail`: `error CS…`, wyjątek), 2, 3 i 64 jak wyżej. **Kodu 4 tu nie ma:**
podgląd zawsze pokazuje bieżący kod, więc to, że nikt go teraz nie ogląda, nie jest błędem.
`devices` to telefony z otwartym podglądem, które dostały „odśwież”, a `public_url` to adres strony bez tokenu.
Gdy aplikacja kończy się bez błędów kompilacji (np. `dotnet watch` po restarcie), RemoteAppTester sam
ją wznawia, więc nie trzeba ponawiać sygnału.

- **Adres publiczny:** aplikacja dostaje `RAT_PUBLIC_URL` / `RAT_PUBLIC_ORIGIN`, `RAT_PUBLIC_HOST`,
  `RAT_PUBLIC_PORT`, `RAT_PUBLIC_HTTPS_TRUSTED`. Używaj ich do originu, domeny passkey (RP ID =
  `RAT_PUBLIC_HOST`), adresów zwrotnych i ciasteczek `Secure`. Port projektu jest stały.
- **Sekrety podglądu** (hasło do bazy testowej, klucze API) nie idą do repozytorium ani do
  `launchSettings.json`:
  ```sh
  rt env set EK_DB_HOST=db.local EK_DB_USER=test
  printf '%s' "$HASLO" | rt env set EK_DB_PASSWORD      # bez "=": wartość ze standardowego wejścia
  rt env                                                 # same nazwy
  rt env unset EK_DB_USER
  ```
  Wartości są w pliku poza repozytorium (`/var/lib/remoteapptester/preview-env/`, prawa 600),
  a działający podgląd uruchamia się z nimi ponownie. Nie pojawiają się w logu podglądu
  (`***`), statusie ani folderze projektu. Nie wypisuj ich w logach aplikacji.

Przykład wyniku (`.remoteapptester-status.json`):

```json
{
  "request": "033c043c30cbfb36",
  "action": "push",
  "state": "done",
  "message": "Gotowe — wysłano na telefony: 1; potwierdziło: 0.",
  "project": "apka",
  "build_id": "hnx2lu1xw8",
  "phase": "DONE",
  "sha256": "ebd707aa…",
  "size_bytes": 18234567,
  "install": "ask",
  "devices": [{"id": "…", "name": "Pixel", "online": true, "handled": false}],
  "updated_at": "2026-11-06T20:21:22Z"
}
```

`action` przyjmuje wartości `push`, `build` albo `note`, a `state` wartości `queued`, `running`,
`done`, `rejected`, `failed` albo `cancelled`. Przy `failed` w polu `log_tail` jest ostatnie
40 linii logu builda.

## Przygotowanie agenta na VPS (robi człowiek)

```sh
sudo bash install.sh --add-user <login-agenta>   # konto agenta w grupie projektów, bez sudo
sudo rt n aplikacja --flutter                    # albo: sudo rt a /srv/remoteapptester/projects/<folder>
sudo rt o aplikacja --install ask --agent-push on
```

Agent pracuje w `/srv/remoteapptester/projects/<projekt>` i używa wyłącznie `rt sg`, `rt push`,
`rt st` i `rt env`, które działają bez `sudo`. Pozostałe polecenia `rt` wymagają `sudo` i są dla człowieka.

## Zasady

- Nie zatwierdzaj komend z `REMOTEAPPTESTER.md` sam (`rt pr import`): to decyzja człowieka.
- Notatka `-m` to krótki tekst do 300 znaków bez sekretów, bo wyświetla się na telefonie.
- Pliki `.remoteapptester-*` są wykluczone z gita automatycznie; nie dopisuj ich do `.gitignore`.
- Sekrety aplikacji web: `rt env set`, nigdy w plikach repozytorium.
- Wysyłaj wersje debug do testów, a kluczy podpisu release nie trzymaj w folderze agenta.
