# desktop_app/ — RemoteAppTester na Windows (aplikacja okienkowa)

🌐 [English](README.md) · **Polski**

Flutter Windows. Uruchamia rdzeń hosta (`../host`, `HostRuntime`) we własnym procesie:
zaszyfrowana baza projektów, równoległe buildy, dostawy i serwer dla telefonów (Tailscale),
lokalny kanał `127.0.0.1` dla `rt b`.

Dwa tryby pracy (wybór przy pierwszym uruchomieniu, zmiana w Ustawienia → Tryb pracy, pole `mode`
w `config/ui.json`):

- **host**: komputer buduje (wszystko powyżej);
- **odbiór**: komputer łączy się z serwerem RemoteAppTester (np. VPS) jak telefon, bez `HostRuntime`:
  otwiera strony w domyślnej przeglądarce (przez tunel na pętli zwrotnej z przypiętym certyfikatem,
  gdy serwer nie ma HTTPS Tailscale), pobiera instalki Android i instaluje je przez `adb`.

```
lib/
├── main.dart            # start: katalog danych, tryb, jedna kopia, zasobnik, okno (--minimized przy autostarcie)
├── app_mode.dart        # tryb pracy i opcje trybu odbioru (config/ui.json)
├── app_controller.dart  # stan aplikacji nad HostRuntime (projekty, buildy na żywo, propozycje agentów)
├── receiver/            # tryb odbioru
│   ├── server_pairing.dart      # link parowania + dane parowania chronione DPAPI
│   ├── server_client.dart       # klient gRPC: przypięty TLS + HMAC (jak telefon)
│   ├── receiver_controller.dart # projekty, podglądy, buildy, dostawy, adb
│   ├── preview_tunnel.dart      # tunel localhost → TLS z certyfikatem z parowania
│   ├── adb.dart                 # szukanie adb, urządzenia, adb install
│   └── ui/                      # parowanie, aplikacje z serwera, ustawienia, pasek stanu
└── ui/
    ├── mode_choice_page.dart # pierwsze uruchomienie: wybór trybu; sekcja trybu w ustawieniach
    ├── home_page.dart       # nawigacja + pasek stanu (Tailscale, buildy, telefony online)
    ├── projects_page.dart   # lista projektów, dodawanie (istniejący / pusty / Flutter)
    ├── project_detail.dart  # Budowanie: wariant, Zbuduj i wyślij, telefony, log na żywo, historia
    ├── commands_tab.dart    # edytor komend + propozycje z REMOTEAPPTESTER.md
    ├── options_tab.dart     # opcje projektu (instalacja, uruchomienie, telefony, wyzwalacze)
    ├── phones_page.dart     # parowanie QR, online, odwołanie
    ├── tailscale_policy_dialog.dart  # generator ACL Tailscale (telefony, serwery, komputery w trybie odbioru)
    └── settings_page.dart   # autostart, równoległość, wstrzymanie, diagnostyka
```

Uruchomienie deweloperskie: `flutter run -d windows`. Wymaga trybu dewelopera Windows
(wtyczki natywne: `window_manager`, `tray_manager`, `file_selector`).
Dane: `%LOCALAPPDATA%\RemoteAppTester` (albo `REMOTEAPPTESTER_HOME`).
