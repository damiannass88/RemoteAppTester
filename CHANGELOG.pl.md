# Zmiany w RemoteAppTester

🌐 [English](CHANGELOG.md) · **Polski**

Wcześniejsze wersje: [docs/IMPLEMENTATION_PLAN.md](docs/IMPLEMENTATION_PLAN.md).

## 0.9.1 — reguły dostępu Tailscale dla komputera w trybie odbioru

**Aktualizacja** (dane, przypisane projekty i sparowane telefony zostają):

- Linux / VPS, jedno polecenie:
  ```sh
  curl -fsSLO https://github.com/damiannass88/RemoteAppTester/releases/download/v0.9.1/RemoteAppTester-linux-0.9.1.tar.gz && tar xzf RemoteAppTester-linux-0.9.1.tar.gz && sudo bash RemoteAppTester-linux-0.9.1/install.sh --no-pair
  ```
- Windows: rozpakuj nową paczkę i uruchom `install.cmd`. Tryb pracy i parowanie zostają.
- Telefon: zainstaluj nowy plik `.apk` na poprzedni (ten sam klucz podpisu, bez odinstalowywania).

### Poprawki

1. **`rt acl --from <komputer>` daje osobną regułę dla komputera w trybie odbioru.** Telefony mają
   swoją regułę, a komputer z Windows swoją, tylko do serwerów (port usługi i porty podglądu). Jeśli
   ten sam komputer jest też na liście `--with` (raz buduje, raz odbiera), nie dostaje reguły do
   samego siebie. `--from` przyjmuje nazwę z Tailscale, pełną nazwę MagicDNS albo adres IP.
   Przykład na VPS, gdy `dell` w trybie odbioru łączy się z serwerem:
   ```jsonc
   "grants": [
     {"src": ["galaxy-m51-nass", "xiaomi-15-ultra"], "dst": ["agents-vps"], "ip": ["tcp:47051", "tcp:47100-47109"]},
     {"src": ["dell"], "dst": ["agents-vps"], "ip": ["tcp:47051", "tcp:47100-47109"]}
   ]
   ```
2. **Generator JSON dla Tailscale w aplikacji Windows zna komputery w trybie odbioru.**
   - Tryb „Ten komputer buduje aplikacje” (Telefony → Generuj JSON dla Tailscale): nowa lista
     „Komputery w trybie odbioru (łączą się jak telefon)”.
   - Tryb odbioru: generator jest też tutaj (ekran parowania i Ustawienia → Serwer). Ten komputer jest
     źródłem, a serwer z parowania (albo z wklejonego linku) jest zaznaczony sam. Działa także wtedy,
     gdy serwer ma jeszcze starszą wersję bez `--from`.
3. **Ekran parowania w trybie odbioru: reguły dostępu są teraz krokiem 2, przed linkiem parowania.**
   Wcześniej były na końcu, a bez nich „Połącz” kończyło się błędem „Brak połączenia z serwerem”.

## 0.9.0 — tryb odbioru w Windows: komputer łączy się z VPS jak telefon

Zawiera też nową ikonę z 0.8.1 (ta wersja nie była osobno publikowana).

**Aktualizacja** (dane, przypisane projekty i sparowane telefony zostają):

- Linux / VPS, jedno polecenie:
  ```sh
  curl -fsSLO https://github.com/damiannass88/RemoteAppTester/releases/download/v0.9.0/RemoteAppTester-linux-0.9.0.tar.gz && tar xzf RemoteAppTester-linux-0.9.0.tar.gz && sudo bash RemoteAppTester-linux-0.9.0/install.sh --no-pair
  ```
- Windows: rozpakuj nową paczkę i uruchom `install.cmd`. Dotychczasowa instalacja zostaje w trybie
  „Ten komputer buduje aplikacje”, a tryb odbioru włączysz w **Ustawienia → Tryb pracy**.
- Telefon: zainstaluj nowy plik `.apk` na poprzedni (ten sam klucz podpisu, bez odinstalowywania).

### Nowe funkcje

1. **Wybór trybu pracy w aplikacji Windows.** Przy pierwszym uruchomieniu (i w Ustawieniach → Tryb
   pracy) wybierasz:
   - **Ten komputer buduje aplikacje** (jak dotąd): projekty, buildy, serwer dla telefonów, `rt b`;
   - **Odbiór z serwera (VPS)**: projekty i agent AI są na serwerze, a Windows łączy się z nim jak
     telefon.

   Przełączenie uruchamia aplikację ponownie. Dane obu trybów zostają, więc można wracać.
2. **Tryb odbioru: Windows łączy się z serwerem i otwiera testowane aplikacje.**
   - **Parowanie** jak telefonu: na serwerze `sudo rt p "nazwa-komputera"`, a w Windows wklejasz
     link `remoteapptester://pair?…`. Komputer od razu wymienia jednorazowy kod na własny sekret.
     Dane parowania (adres, sekret, odcisk certyfikatu) są w pliku zaszyfrowanym DPAPI.
   - **Aplikacje web:** „Otwórz w przeglądarce” uruchamia podgląd na serwerze i otwiera stronę
     w domyślnej przeglądarce Windows. Z HTTPS Tailscale (0.8) to zwykły adres
     `https://serwer.tailnet.ts.net:port`. Bez niego strona idzie przez **lokalny tunel**
     `http://localhost:<port>`, który sprawdza certyfikat serwera odciskiem z parowania (jak WebView
     na telefonie), więc przeglądarka nie pokazuje ostrzeżenia.
   - **Gdy agent AI zgłosi zmiany** (`rt sg`), strona aplikacji web otwiera się sama (opcja,
     domyślnie włączona). Przy zmianach na już otwartej stronie słychać dźwięk i pojawia się
     „odśwież (F5)”. Do wyboru jest też nowa karta po każdej zmianie. Komputer z otwartą stroną agent
     widzi w `rt st` jako oglądający.
   - **Zgłoś problem agentowi:** opis i opcjonalny zrzut ekranu (PNG/JPEG do 6 MB) trafiają do
     `.remoteapptester-feedback.md` w folderze projektu na serwerze.
   - **Aplikacje Android:** „Zbuduj i pobierz” (gdy projekt pozwala budować z telefonu), log builda
     na żywo, „Pobierz ostatnią wersję” i przełącznik „Wysyłaj nowe wersje na ten komputer”. Instalka
     jest sprawdzana sumą SHA-256, a potem **instalowana przez adb** w emulatorze Androida albo na
     telefonie na kablu USB, jeśli są adb i urządzenie (adb z Android Studio / Platform-Tools jest
     wykrywane samo). Bez nich instalka czeka w folderze („Pokaż w folderze”).
   - Pasek stanu pokazuje połączenie z serwerem, otwarte strony, odbiór nowych wersji i urządzenie adb.
     Po odrzuceniu parowania albo zmianie certyfikatu aplikacja przestaje ponawiać i prosi o ponowne
     parowanie, zamiast blokować się na serwerze.
   - Autostart przy logowaniu działa też w trybie odbioru: aplikacja startuje schowana w zasobniku
     i od razu łączy się z serwerem.
3. **`rt acl --from <komputer>`:** reguły dostępu Tailscale wpuszczają komputer w trybie odbioru tak
   jak telefony (port usługi i porty podglądu). Bez reguł ACL z RemoteAppTestera nic nie trzeba robić.

### Bezpieczeństwo

Ocena w [docs/SECURITY.md](docs/SECURITY.md#tryb-odbioru-w-windows-09). W skrócie: ten sam kanał co
telefon (TLS z przypiętym certyfikatem + HMAC na każdym żądaniu), sekret w DPAPI, a tunel podglądu
słucha tylko na pętli zwrotnej i przyjmuje wyłącznie certyfikat z parowania.

## 0.8.1 — nowa ikona

**Aktualizacja** (dane, przypisane projekty i sparowane telefony zostają):

- Linux / VPS, jedno polecenie:
  ```sh
  curl -fsSLO https://github.com/damiannass88/RemoteAppTester/releases/download/v0.8.1/RemoteAppTester-linux-0.8.1.tar.gz && tar xzf RemoteAppTester-linux-0.8.1.tar.gz && sudo bash RemoteAppTester-linux-0.8.1/install.sh --no-pair
  ```
- Windows: rozpakuj nową paczkę i uruchom `install.cmd`.
- Telefon: zainstaluj nowy plik `.apk` na poprzedni (ten sam klucz podpisu, bez odinstalowywania).

### Zmiany

- **Nowa ikona:** granatowy monogram RT na złotym tle. Na telefonie (zwykła, adaptacyjna
  i monochromatyczna dla ikon tematycznych Androida 13+), w Windows (okno, plik `.exe`, zasobnik)
  i w README.
- `tool/icons/make_icons.py` robi wszystkie rozmiary z jednego obrazu
  `tool/icons/source/icon-full.png`: sam wyciąga litery i tło bez liter dla ikony adaptacyjnej.
  `docs/assets/icon.svg` usunięty.

## 0.8.0 — podgląd web po HTTPS, sekrety poza repozytorium, pasek jak w przeglądarce

**Aktualizacja** (dane, przypisane projekty i sparowane telefony zostają):

- Linux / VPS, jedno polecenie:
  ```sh
  curl -fsSLO https://github.com/damiannass88/RemoteAppTester/releases/download/v0.8.0/RemoteAppTester-linux-0.8.0.tar.gz && tar xzf RemoteAppTester-linux-0.8.0.tar.gz && sudo bash RemoteAppTester-linux-0.8.0/install.sh --no-pair --preview-https
  ```
  (`--preview-https` raz ustawia użytkownika usługi jako operatora Tailscale, opis niżej; bez tej
  opcji podgląd działa jak dotąd).
- Windows: rozpakuj nową paczkę i uruchom `install.cmd`.
- Telefon: zainstaluj nowy plik `.apk` na poprzedni.

### Poprawione błędy

1. **Fałszywe „Compilation failed (0 errors)” w podglądzie ASP.NET.** Przy restarcie podglądu
   stary `dotnet watch` wypisywał jeszcze „Application is shutting down… Exited… Waiting for a file
   to change”, a RemoteAppTester brał to za błąd kompilacji nowego serwera. Teraz:
   - linie starego serwera (po restarcie) trafiają do logu, ale nie zmieniają stanu podglądu;
   - „Waiting for a file to change” bez błędów `error CS…`/`RZ…`/`MSB…` oznacza, że aplikacja się
     zakończyła, a nie że kompilacja się nie powiodła. RemoteAppTester sam uruchamia ją ponownie
     (do 2 razy z rzędu). `failed` zwraca tylko przy prawdziwych błędach kompilacji albo wtedy, gdy
     aplikacja ciągle przerywa start (np. wyjątek, który widać w `log_tail`).
2. **„Code changed — compiling again…” jako `state=failed`.** Komunikat przejściowy mógł zostać
   wynikiem, gdy podgląd kończył się w tej samej chwili. Teraz ostateczny komunikat jest ustawiany
   przed zakończeniem, a `--wait` czeka na wynik nowej kompilacji.
3. **Kod wyjścia 4 przy `state=done` w podglądzie web.** Kod 4 („nikt nie dostał wersji”) dotyczy
   tylko instalek APK (`rt sg --build` w projekcie Android i `rt push`). Podgląd web niczego nie
   dostarcza: strona zawsze pokazuje bieżący kod, więc `rt sg --build --wait` zwraca 0, gdy strona
   działa. `rt st --json` ma zawsze pole `devices`. W podglądzie są to telefony z otwartym podglądem,
   które dostały „odśwież”, a pusta lista znaczy, że nikt teraz nie ogląda strony. Dochodzą pola
   `public_url` (adres bez tokenu) i `https`. Kody opisują `REMOTEAPPTESTER.md`, `rt push --help`
   i [docs/AGENCI_AI.md](docs/AGENCI_AI.md).
4. **Dwa podglądy naraz wylogowywały się nawzajem.** Podglądy pod jedną nazwą hosta dzieliły ciasteczko
   sesji, a ciasteczka nie rozróżniają portów. Teraz każdy podgląd ma ciasteczko o własnej nazwie.

### Nowe funkcje

5. **Podgląd web po HTTPS pod nazwą MagicDNS.** Gdy Tailscale na to pozwala, podgląd ma adres
   `https://<komputer>.<tailnet>.ts.net:<port>` ze zwykłym certyfikatem Tailscale (`tailscale serve`,
   tylko w Twojej sieci Tailscale, nigdy `funnel`). Wtedy działają secure context, geolokalizacja,
   service workery i ciasteczka `Secure`, a w Chrome także passkey/WebAuthn (RP ID = nazwa komputera)
   i Contact Picker. Każdy projekt ma **stały port**, więc i stały origin.
   - Aplikacja dostaje przy starcie zmienne `RAT_PUBLIC_URL`, `RAT_PUBLIC_ORIGIN`, `RAT_PUBLIC_HOST`,
     `RAT_PUBLIC_PORT` i `RAT_PUBLIC_HTTPS_TRUSTED`. Dzięki nim ustawisz origin i domenę passkey (np. w
     iKolejce `EK_PUBLIC_URL=$RAT_PUBLIC_URL`, `EK_PASSKEY_DOMAIN=$RAT_PUBLIC_HOST`). ASP.NET dostaje
     też `ASPNETCORE_FORWARDEDHEADERS_ENABLED=true`, więc widzi schemat https z proxy.
   - **Co włączyć raz:** w panelu Tailscale (login.tailscale.com → **DNS**) **MagicDNS** i
     **HTTPS Certificates**. Na Linuksie dodatkowo `sudo tailscale set --operator=remoteapptester`
     (albo instalator z `--preview-https`). Agent dalej używa tylko `rt sg`.
   - `rt dr` sprawdza oba warunki. Bez nich podgląd działa jak dotąd, z certyfikatem komputera
     sprawdzanym odciskiem z parowania. W logu podglądu widać wtedy powód i co zrobić.
6. **Zmienne środowiska podglądu poza repozytorium:** `rt env set KLUCZ=wartość`,
   `rt env unset KLUCZ`, `rt env` (same nazwy). Działa bez sudo, także dla agenta. Wartości trafiają do
   `<dane RemoteAppTestera>/preview-env/<projekt>.env` (Linux: `/var/lib/remoteapptester`, katalog 700,
   plik 600) i są wstrzykiwane przy starcie podglądu, a działający podgląd uruchamia się ponownie.
   Nie pojawiają się w logu podglądu (są zamieniane na `***`), w statusie, w dzienniku operacji ani
   w folderze projektu. `rt env set KLUCZ` bez `=` czyta wartość ze standardowego wejścia (bez echa),
   więc nie trafia ona do historii powłoki. Koniec z `launchSettings.json` i `git update-index --skip-worktree`.
7. **Pliki RemoteAppTestera automatycznie poza gitem.** `.remoteapptester-*` (sygnał, status, instalka,
   zgłoszenia, zrzuty, `rt env`) i `REMOTEAPPTESTER.md` są dopisywane do `.git/info/exclude`
   (także w worktree). `.gitignore` projektu zostaje bez zmian.
8. **Zrzut ekranu w zgłoszeniu z telefonu.** Robak robi zrzut widocznej strony. W oknie zgłoszenia
   widać miniaturę i pole „Dołącz zrzut ekranu”. Zrzut trafia do `.remoteapptester-feedback/<data>.png`
   z odnośnikiem we wpisie `.remoteapptester-feedback.md`. Host przyjmuje tylko PNG/JPEG do 6 MB
   i trzyma 30 ostatnich zrzutów.

### Telefon: podgląd jak w przeglądarce

- **Przeciągnij stronę w dół, żeby ją odświeżyć**, jak w Chrome. Działa też w przewijanych
  kontenerach, a strony, które same obsługują przeciąganie (mapy, rysowanie), nie są zakłócane.
- Dolny pasek: **wstecz, dalej, odśwież** (w trakcie wczytywania: zatrzymaj), **widok telefonu /
  komputera** i **log serwera** z czerwoną kropką przy błędzie kompilacji.
- U góry: nazwa projektu i **adres strony z kłódką**. Po dotknięciu widać szczegóły połączenia,
  „Kopiuj adres” i „Otwórz w Chrome”. Robak to zgłoszenie dla agenta, a menu ⋮ ma opisane
  pozycje: „Uruchom serwer od nowa” (pełna kompilacja) i „Zatrzymaj podgląd”.
- Restart serwera po zmianach agenta i błąd kompilacji widać na wąskim pasku nad stroną, a strona
  zostaje na ekranie.
- **Otwórz w Chrome** otwiera bieżącą stronę w karcie Chrome (passkey, Contact Picker, pełna przeglądarka).
- Strona może poprosić o **lokalizację** (najpierw pyta RemoteAppTester, z adresem strony, potem
  Android) i o **aparat**. Zgoda dotyczy tylko tej strony, a mikrofon nie jest udostępniany.

### Nowe ikony

Telefon z zieloną strzałką „instaluj” i falami sygnału (nowa wersja przychodzi zdalnie przez Tailscale),
w kolorach projektu. Na Androidzie jest ikona adaptacyjna z warstwą monochromatyczną (ikony tematyczne
Androida 13+), a w Windows ikona okna i zasobnika. Źródło: `tool/icons/make_icons.py`, `docs/assets/icon.svg`.

### Bezpieczeństwo

Ocena każdej zmiany jest w [docs/SECURITY.md](docs/SECURITY.md#podgląd-stron-08-https-sekrety-zrzuty).
W skrócie: HTTPS jest tylko w sieci Tailscale, token podglądu działa jak dotąd, a sekrety są poza
repozytorium i logami. Dwie rzeczy są świadomym kompromisem: nazwa komputera trafia do publicznego
rejestru certyfikatów (Certificate Transparency), a operator Tailscale może zmieniać ustawienia
`serve` tego komputera.
