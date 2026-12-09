# Bezpieczeństwo i prywatność — RemoteAppTester

🌐 [English](en/SECURITY.md) · **Polski**

> Decyzje S1–S10: [PROJECT_ASSUMPTIONS.md](PROJECT_ASSUMPTIONS.md), sekcja 7. Szczegółowa
> architektura i uzasadnienia warstwy transportu (odziedziczone z RemoteDevelopment, gdzie
> zostały zweryfikowane end-to-end, także z prawdziwym telefonem):
> [architektura-remote-build.md](architektura-remote-build.md), sekcja 6. Zgłaszanie podatności:
> [.github/SECURITY.md](../.github/SECURITY.md).

## Model zagrożeń

| Zagrożenie | Zabezpieczenie | Stan |
|---|---|---|
| Przejęte konto Tailscale / błąd ACL | TLS z certyfikatem przypiętym przy parowaniu, niezależny od Tailscale | działa |
| Atak powtórzeniowy (replay) | HMAC z nonce + timestamp, okno ~60 s, pamięć nonce per urządzenie | działa |
| Telefon wysyła polecenie powłoki / ścieżkę | kontrakt nie ma takich pól; tylko `project_id`, `build_id` i nazwa wariantu z listy hosta; komendy wyłącznie z bazy | działa |
| **Agent AI / repozytorium zmienia komendy budowania** | komendy WYŁĄCZNIE w zaszyfrowanej bazie (SQLite3MultipleCiphers, klucz w DPAPI); `REMOTEAPPTESTER.md` w folderze to tylko propozycja — do bazy po jawnym zatwierdzeniu w aplikacji (podgląd obok obecnych komend); ścisła walidacja bloku | działa |
| **Agent AI zatwierdza własną propozycję** | zatwierdzenie tylko w oknie aplikacji albo w interaktywnym terminalu (`rt pr import` odmawia bez konsoli, np. `echo t \| rt pr import`); wytyczne w REMOTEAPPTESTER.md mówią agentom, że to decyzja człowieka | działa |
| **Kopia programu bez szyfrowania bazy** | start sprawdza obecność SQLite3MultipleCiphers i odmawia działania bez niej (nie powstanie jawna baza) | działa |
| **Ręczna/ukryta zmiana bazy** | strony bazy szyfrowane i uwierzytelnione — modyfikacja pliku = błąd otwarcia; inne konta Windows nie odczytają klucza (DPAPI) | działa |
| **Fałszywy wyzwalacz lokalny od innego procesu** | kanał tylko `127.0.0.1` + token w SecretStore (porównanie w stałym czasie); żądania z przeglądarki (`Origin`) odrzucane; tylko znane projekty; najgorszy skutek = build skonfigurowanego folderu (kolejka, debounce) | działa |
| **Automatyczna instalacja czegoś nieoczekiwanego** | tylko sparowane, nieodwołane urządzenia z `deliver.devices`; artefakt pobiera wyłącznie zlecający lub adresat; SHA-256 w uwierzytelnionym kanale; zmiana `applicationId` = pytanie użytkownika; Android wymusza zgodność podpisu przy aktualizacji; `install: auto` to świadomy wybór w pliku projektu | działa |
| MITM podmienia APK | cały kanał uwierzytelniony (TLS pinning + HMAC); SHA-256 jako kontrola integralności w jego obrębie | działa |
| Path traversal przez `project_id` / wzorzec instalki | `project_id` losowy, mapowany w bazie na świadomie przypisany folder; wzorzec instalki względny, bez `..`, wynik sprawdzany po rozwiązaniu dowiązań (musi leżeć w folderze) | działa |
| Podejrzany lub wykradziony kod parowania | kod jednorazowy i ważny 1 godzinę; telefon od razu wymienia go na własny sekret, a stary przestaje działać; rotacja sekretu co 30 dni; kopiowanie linku z ostrzeżeniem i czyszczeniem schowka po 2 min | działa |
| Sekret w logu builda | redakcja: przypisania i flagi z hasłami/tokenami, dane w adresach URL, nagłówki Bearer, znane formaty tokenów, klucze prywatne, nazwa użytkownika w ścieżkach; to filtr wzorców, nie gwarancja | działa |
| Kopia zapasowa telefonu | `allowBackup=false` i reguły ekstrakcji: dane aplikacji nie trafiają do chmury ani na nowy telefon | działa |
| Agent AI na tym samym koncie | szyfrowanie DPAPI nie chroni przed programem działającym jako użytkownik; granica „tylko sygnał” jest wtedy umową, nie barierą. Zalecenie: agent i build w sandboksie (zakładka Informacje) | ryzyko świadome |
| Build wykonuje kod z repozytorium | Gradle i inne narzędzia uruchamiają skrypty projektu; build w tym samym środowisku co agent | ryzyko świadome |
| Zgubiony telefon | Keystore, blokada aplikacji (odcisk palca/PIN przy starcie i po powrocie z tła), biometria/PIN przed wrażliwymi akcjami, pojedyncze odwołanie `remoteapptester revoke` | działa |
| Inny użytkownik / malware na hoście czyta sekrety | Windows DPAPI; Linux plik `0600` użytkownika `remoteapptester`; nigdy plaintext | działa |
| Brute-force / DoS | rate limiting per urządzenie, lockout per adres źródłowy, jeden build naraz, kill-switch | działa |
| Wyciek sekretów w logach builda | redakcja wzorców `*_KEY`/`*_TOKEN`/`*_PASSWORD`/`*_SECRET` przed wysłaniem na telefon | działa |
| Telefon A widzi buildy/logi telefonu B | strumień tylko do zlecającego; `GetBuildStatus`/`CancelBuild` sprawdzają `device_id` | działa |
| Zdalne dopisanie nowego urządzenia | parowanie wyłącznie lokalnie w terminalu hosta; brak RPC parowania | działa |
| Ujawnienie klucza produkcyjnego | wyłącznie klucz deweloperski/testowy w tym pipeline | polityka |
| Host dostępny z internetu | bind tylko na adres Tailscale; brak adresu = brak startu (nigdy fallback na `0.0.0.0`); instalator nie otwiera portów | działa |
| Agent AI (lub cokolwiek w folderze) wysyła sygnał | sygnał = plik `.remoteapptester-signal` w folderze projektu, bez tokenu i bez dostępu do bazy; z pliku brane są tylko: „są zmiany”, `build: true/false` i notatka (≤ 300 znaków, jedna linia, bez znaków sterujących i kierunkowych); dowiązania i pliki > 4 KB odrzucane bez czytania; build tylko gdy opcja projektu „Sygnał agenta uruchamia build” jest włączona, nie przy wstrzymaniu, zawsze komendami z bazy; kolejne sygnały nie mnożą buildów (deduplikacja w kolejce) | działa |
| Telefon zmienia opcje projektu | `UpdateProjectOptions` (HMAC jak każde RPC) zmienia tylko: tryb instalacji, uruchamianie, sygnał agenta i dostawy na TEN telefon; komend i „budowania z telefonu” nie zmienia; każda zmiana w logu audytowym | działa |
| Odwołany telefon ponawia połączenia | znany, odwołany `device_id` nie liczy się do blokady adresu (inaczej blokowałby się bez końca, także po ponownym parowaniu); własny limit żądań, jeden wpis w logu na 5 min; aktywny telefon przechodzi przez blokadę adresu, ale jego błędne podpisy blokują jego identyfikator | działa |
| Podstawiona baza delty | telefon podaje tylko sumę SHA-256 swojej wersji; host szuka jej wyłącznie wśród instalek tego samego projektu; telefon sprawdza sumę przesłanego pliku i sumę złożonej instalki z sumą builda — inna instalka niż zbudowana nie przejdzie | działa |
| Wyciek prywatnych danych na telefon | na telefon: nazwa folderu, typ, postęp, log po redakcji, artefakt — bez ścieżek dysku i nazw użytkownika | działa |

## Podgląd stron (0.8): HTTPS, sekrety, zrzuty

Ocena zmian z 0.8.0. Zasada się nie zmienia: podgląd jest dostępny tylko w Twojej sieci Tailscale,
a każde wejście wymaga jednorazowego tokenu z uwierzytelnionego RPC (potem ciasteczko HttpOnly).

| Zmiana | Ryzyko | Zabezpieczenie / decyzja | Stan |
|---|---|---|---|
| HTTPS przez `tailscale serve` (nazwa MagicDNS, certyfikat Let's Encrypt od Tailscale) | strona dostępna dla innych urządzeń w tailnecie | `serve`, nigdy `funnel`: adres nie wychodzi poza tailnet; dalej token podglądu + ciasteczko; serwer aplikacji słucha tylko na `127.0.0.1`; reguły z `rt acl` wpuszczają na porty podglądu tylko telefony | działa |
| Włączenie HTTPS Certificates w Tailscale | nazwa komputera i tailnetu (np. `agents-vps.tail2ff74a.ts.net`) trafia do publicznego rejestru Certificate Transparency | to nazwa, a nie dostęp, bo adres działa tylko w tailnecie. Nie nadawaj komputerowi nazwy z poufną informacją. Decyzja użytkownika (panel Tailscale) | ryzyko świadome |
| `tailscale set --operator=remoteapptester` | użytkownik usługi może zmieniać ustawienia Tailscale tego komputera (`serve`, a jeśli polityka tailnetu ma atrybut `funnel`, także `funnel`). Przejęcie konta usługi pozwoliłoby wystawić port do internetu | RemoteAppTester ustawia tylko `serve` na własnych portach podglądu i zdejmuje je po zatrzymaniu. Reguły z `rt acl` nie zawierają atrybutu `funnel`; jeśli Twoja polityka go ma (domyślna polityka nowych tailnetów), usuń go, gdy nie używasz Funnel. Ustawia to człowiek, raz (`sudo` albo `install.sh --preview-https`) | ryzyko świadome |
| Fallback bez HTTPS Tailscale | brak secure context dla części API | certyfikat komputera sprawdzany odciskiem z parowania (jak dotąd); „Otwórz w Chrome” jest wtedy ukryte (Chrome nie zna tego certyfikatu) | działa |
| `RAT_PUBLIC_URL` / `RAT_PUBLIC_HOST` dla aplikacji | brak (adres bez tokenu) | token nigdy nie trafia do zmiennych ani do statusu (`public_url` jest bez tokenu) | działa |
| Stały port projektu | ciasteczka i passkey dzielone między projektami na tym samym hoście (ten sam RP ID / host, inne porty) | ciasteczka nie rozróżniają portów, więc projekty na jednym hoście widzą nawzajem ciasteczka bez prefiksu `__Host-`. Ciasteczko podglądu jest HttpOnly, ma osobną nazwę dla każdego podglądu i nie trafia do aplikacji. Testowe konta w różnych projektach to świadomy kompromis | ryzyko świadome |
| Zmienne podglądu (`rt env`) | sekret w repozytorium, logu albo statusie | wartości w `<dane>/preview-env/<id>.env` (katalog 700, plik 600, właściciel: użytkownik usługi); prośba agenta przechodzi przez plik `.remoteapptester-env` (prawa 640, grupa usługi), który RemoteAppTester usuwa w ciągu ~3 s i zastępuje samymi nazwami; wartości ≥ 4 znaków zamieniane na `***` w logu podglądu i zgłoszeniach; dziennik operacji zapisuje tylko nazwy; zablokowane nazwy zmieniające uruchamianie procesów (`PATH`, `LD_*`, `DYLD_*`, `BASH_ENV`, `PORT`, `RAT_*`…) | działa |
| Agent a sekrety | agent (i każdy kod projektu) może odczytać zmienne, bo aplikacja dostaje je przy starcie, a agent zmienia jej kod | `rt env` chroni przed commitem i wyciekiem w logach, nie przed agentem. Wpisuj tylko dane testowe (osobna baza, klucze testowe) | ryzyko świadome |
| `.git/info/exclude` | brak (zmiana lokalna, bez commitów) | tylko dopisanie wzorców; dowiązania pomijane; `.gitignore` projektu nietknięty | działa |
| Zrzut ekranu w zgłoszeniu | zrzut może pokazać dane z testowanej strony; podstawiony plik | robi go tylko robak, a dołączenie można wyłączyć w oknie zgłoszenia; host przyjmuje tylko PNG/JPEG (sprawdza nagłówek) ≤ 6 MB, zapisuje pod własną nazwą (data) w `.remoteapptester-feedback/`, odrzuca dowiązania, trzyma 30 ostatnich; plik poza gitem | działa |
| Wiadomości strony do aplikacji (gest odświeżania) | strona testowana wywołuje kanał `RtPreview` | kanał rozumie tylko `pull:<liczba>` i `release:<liczba>`; najgorszy skutek: przeładowanie tej samej strony | działa |
| Lokalizacja i aparat dla strony | strona testowana pyta o dane telefonu | najpierw okno RemoteAppTestera z adresem strony, potem uprawnienie Androida (pytane dopiero wtedy); zgoda tylko na tę stronę, nie jest zapamiętywana; mikrofon zawsze odmawiany | działa |
| „Otwórz w Chrome” | adres z tokenem w historii Chrome | token działa tylko w tailnecie i tylko dopóki działa ten podgląd (nowy start = nowy token) | ryzyko świadome |

## Tryb odbioru w Windows (0.9)

Komputer z Windows w trybie odbioru łączy się z serwerem (np. VPS) jak telefon. Zasada się nie
zmienia: serwer jest jedynym źródłem komend, a odbiornik wskazuje tylko identyfikatory projektów.

| Zmiana | Ryzyko | Zabezpieczenie / decyzja | Stan |
|---|---|---|---|
| Nowy rodzaj klienta gRPC | słabszy kanał niż na telefonie | ten sam protokół: TLS z certyfikatem przypiętym odciskiem z linku parowania (inny certyfikat = przerwane połączenie i komunikat, bez „zaufaj mimo to”) i HMAC z nonce/znacznikiem czasu na każdym żądaniu; wszystkie RPC przez jedną klasę, która zawsze podpisuje | działa |
| Dane parowania na dysku Windows | kradzież sekretu albo podmiana odcisku certyfikatu | adres, sekret i odcisk w jednym pliku `receiver/server.bin` chronionym DPAPI (konto Windows), jak sekrety hosta; jednorazowy kod z linku od razu wymieniany na własny sekret (`RotateSecret`), potem co 30 dni; dopiero udana wymiana zapisuje parowanie | działa |
| Ponawianie po odrzuceniu | blokada adresu na serwerze, szum w logu | po `unauthenticated` albo zmianie certyfikatu aplikacja przestaje ponawiać i czeka na nowe parowanie albo „Połącz ponownie” | działa |
| Lokalny tunel podglądu (gdy serwer nie ma HTTPS Tailscale) | inny program na tym komputerze łączy się z tunelem; podstawiony serwer | tunel słucha tylko na pętli zwrotnej (127.0.0.1 i ::1) na losowym porcie, a po drugiej stronie przyjmuje WYŁĄCZNIE certyfikat z parowania; do strony i tak potrzebny jest token podglądu (ciasteczko HttpOnly). Lokalny program tego samego użytkownika mógłby korzystać z tunelu tylko z tokenem; konto Windows to granica zaufania | ryzyko świadome |
| Adres z tokenem w domyślnej przeglądarce | token w historii przeglądarki | jak „Otwórz w Chrome” na telefonie: token działa tylko w tailnecie i tylko dopóki działa ten podgląd | ryzyko świadome |
| Instalka APK na Windows | podmieniona albo uszkodzona instalka trafia do emulatora/telefonu | pobieranie tym samym uwierzytelnionym kanałem, SHA-256 całego pliku z ostatniego fragmentu; niezgodna suma = plik usunięty; `adb install -r` tylko z pliku, który przeszedł kontrolę; instalka tylko w katalogu danych (3 ostatnie na projekt) | działa |
| Automatyczne otwieranie stron | strona otwiera się bez kliknięcia po sygnale agenta | to strona testowanego projektu z serwera, którą agent i tak może zmienić; opcję można wyłączyć; nowe karty tylko po włączeniu osobnej opcji (najwyżej co 15 s) | ryzyko świadome |
| `rt acl --from` | szersza reguła dostępu | dopuszcza wskazane urządzenie wyłącznie na port usługi i porty podglądu, jak telefony; bez `funnel` | działa |
| Jedna kopia aplikacji w trybie odbioru | inny program prosi o pokazanie okna | gniazdo na 127.0.0.1:47058 rozumie tylko prośbę „pokaż okno”; nic innego nie wykonuje | działa |

## Checklist

### Sieć i transport

- [x] Bind wyłącznie na adres interfejsu Tailscale (`host/lib/net/tailscale_interface.dart`).
- [x] TLS z samopodpisanym certyfikatem generowanym przy pierwszym uruchomieniu; odcisk SHA-256
      w kodzie QR; telefon odrzuca inny certyfikat (`CertificatePinningException`); URI
      parowania bez `cert_fp` odrzucane.
- [x] HMAC-SHA256(pairing_secret, method‖payload‖timestamp‖nonce) w metadanych gRPC na każdym
      żądaniu; wszystkie wywołania z telefonu przez `AgentClient`, żeby podpisu nie dało się
      pominąć.
- [ ] **Tailscale ACL** — dla każdego hosta: grant tylko telefon(y) → host na porcie usługi
      (domyślnie `tcp:47051`) i portach podglądu stron (domyślnie `tcp:47100-47109`), reszta
      zabroniona. `rt acl` / przycisk „Generuj JSON dla Tailscale”
      przygotowuje politykę.
- [ ] **Windows Firewall** — reguła przychodząca na port usługi, zawężona do adresu telefonu
      w tailnecie (osobna warstwa od ACL; bez niej Windows po cichu blokuje telefon).
      `remoteapptester doctor` sprawdza jej obecność. Polecenie (PowerShell jako administrator):
      ```powershell
      New-NetFirewallRule -DisplayName "RemoteAppTester (gRPC 47051 - phone only)" `
        -Direction Inbound -Protocol TCP -LocalPort 47051 `
        -RemoteAddress <adres-telefonu-w-tailnecie> -Action Allow -Profile Private -Enabled True
      ```
- [x] Odnawianie połączenia w aplikacji (keepalive 25 s, heartbeat hosta 20 s, zerwanie po
      70 s ciszy, backoff 1–30 s) — zawsze tym samym kanałem TLS pinning + HMAC, bez fallbacku.
      Zweryfikowane klientem testowym `host/tool/e2e_delivery.dart` (zły certyfikat i brak
      HMAC odrzucone).

### Host

- [x] Proces jako zwykły użytkownik (Windows) / dedykowany `remoteapptester` bez sudo (Linux),
      usługa systemd utwardzona (`NoNewPrivileges`, `ProtectSystem=strict`, `ProtectHome`,
      `PrivateTmp`).
- [x] Sekrety w `SecretStore` (DPAPI / `0600`), migracja starych plików plaintext.
- [x] Komendy budowania wyłącznie z zaszyfrowanej bazy (edytor w aplikacji / zatwierdzona
      propozycja z `REMOTEAPPTESTER.md`); każdy krok w osobnym skrypcie `.cmd` w katalogu danych;
      anulowanie zabija całe drzewo procesów.
- [x] Projekty tylko jawnie przypisane (baza); wzorzec instalki nie wychodzi poza folder (testy).
- [x] Redakcja logów (`host/lib/build/log_redactor.dart`).
- [x] Log operacji z `device_id` (audyt, lokalnie).
- [x] Szyfrowanie bazy + test: brak komend w pliku jawnym tekstem, inny klucz = błąd (`test/project_store_test.dart`).
- [x] Propozycje z `REMOTEAPPTESTER.md` nigdy nie stosowane bez zatwierdzenia; ścisła walidacja bloku (testy).
- [x] Lokalny kanał wyzwalacza z tokenem + testy: brak/zły token, `Origin`, nieznany folder,
      `triggers.local`, kill-switch, metoda zawsze z hosta (`test/control_server_test.dart`).
- [x] Dostęp do artefaktu tylko dla zlecającego, adresatów dostawy i telefonów z opcji projektu (testy).
- [ ] Stały klucz debug na hoście, poza folderami projektów (Faza 4).

### Aplikacja Android

- [x] `device_id`, `pairing_secret`, odcisk certyfikatu w Keystore (`flutter_secure_storage`).
- [x] Blokada aplikacji: odcisk palca/PIN przy starcie i po czasie w tle; wyłączenie albo
      osłabienie wymaga potwierdzenia (`app_lock.dart`).
- [x] Biometria/PIN przed startem builda i instalacją (`sensitive_action_gate.dart`).
- [x] SHA-256 i `applicationId` przed instalacją; instalacja przez `PackageInstaller`, bez
      roota i ADB.
- [x] Pobrany APK w prywatnym `cacheDir`, bez uprawnień do pamięci masowej.
- [x] Polityka biometrii dla dostaw (`install: auto` bez, `ask`/zmiana pakietu/ręczny build z).
- [x] `UPDATE_PACKAGES_WITHOUT_USER_ACTION` + `USER_ACTION_NOT_REQUIRED` — działa tylko dla
      aktualizacji pakietów zainstalowanych przez RemoteAppTester; żadnych prób obchodzenia
      Play Protect ani ograniczeń uruchamiania z tła.
- [ ] Test na prawdziwym telefonie (aktualizacja bez okna, uruchomienie po instalacji).

## Weryfikacja z prawdziwym telefonem (po każdej zmianie ścieżki sieć → instalacja)

1. Host: `remoteapptester doctor` — wszystko `[OK]` (w tym Tailscale, zapora na Windows).
2. Telefon: Tailscale połączony; w RemoteAppTester zeskanuj kod z `remoteapptester pair "nazwa"`.
3. Build z telefonu → pobranie → instalacja → uruchomienie.
4. Zmiana sieci w trakcie builda i w trakcie transferu (WiFi → LTE) — build trwa dalej,
   transfer wznawia się od miejsca przerwania.
5. `remoteapptester revoke <device_id>` → kolejne żądanie z telefonu odrzucone.
