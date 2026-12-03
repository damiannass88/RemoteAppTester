import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../discovery/project_traits.dart';
import '../generated/remote_tester.pbenum.dart';
import '../preview/preview_manager.dart';
import '../preview/preview_recipe.dart';
import 'agent_signal.dart';
import 'build_profile.dart';

const agentGuideFileName = 'REMOTEAPPTESTER.md';
const _begin = '<!-- remoteapptester:begin -->';
const _end = '<!-- remoteapptester:end -->';
const _maxGuideBytes = 128 * 1024;

/// Stan pliku `REMOTEAPPTESTER.md` względem komend zapisanych w bazie.
enum GuideStatus {
  /// Brak pliku w folderze.
  missing,

  /// Blok komend zgodny z bazą albo już obsłużony (zaimportowany / odrzucony).
  inSync,

  /// Agent (albo człowiek) zmienił komendy — czekają na zatwierdzenie w aplikacji.
  proposal,

  /// Blok komend niepoprawny — RemoteAppTester nic z nim nie zrobi.
  invalid,
}

class GuideState {
  const GuideState(this.status, {this.profiles = const [], this.hash, this.error});
  final GuideStatus status;

  /// Propozycja z pliku (dla [GuideStatus.proposal]).
  final List<BuildProfile> profiles;

  /// Skrót bloku komend — zapamiętywany po imporcie/odrzuceniu.
  final String? hash;
  final String? error;
}

File agentGuideFile(Directory projectDir) => File(p.join(projectDir.path, agentGuideFileName));

/// Technologia aplikacji web w folderze (np. „ASP.NET”), gdy RemoteAppTester nie ma dla
/// niego receptury APK — wtedy wytyczne dla agentów opisują podgląd strony, nie instalkę.
String? webAppKindOf(Directory projectDir) {
  try {
    if (!projectDir.existsSync() || ProjectTraits.detectKind(projectDir) != ProjectKind.OTHER) return null;
    return detectPreviewRecipe(projectDir)?.kind;
  } on Object {
    return null;
  }
}

/// Zasada wspólna dla wszystkich wytycznych: agent nie przypisuje folderu sam.
const _alreadyAssigned = '**Ten folder jest już przypisany** — nie uruchamiaj `rt a` ani `sudo rt …`. Polecenia agenta\n'
    '   (`rt sg`, `rt push`, `rt st`) działają bez uprawnień administratora i bez hasła. Gdyby tego pliku\n'
    '   zabrakło (np. po `git clean`), RemoteAppTester odtworzy go w ciągu minuty.';

/// Treść `REMOTEAPPTESTER.md`: wytyczne dla agentów AI pracujących w folderze i
/// blok z komendami do uzupełnienia/poprawienia.
///
/// Bezpieczeństwo: plik jest TYLKO propozycją. RemoteAppTester nigdy nie
/// uruchamia komend prosto z niego — po zmianie pokazuje je w aplikacji i
/// zapisuje do zaszyfrowanej bazy dopiero po zatwierdzeniu przez użytkownika.
String renderAgentGuide(String projectName, List<BuildProfile> profiles, {String? webKind}) {
  final yamlBlock = StringBuffer('profiles:\n');
  for (final profile in profiles) {
    yamlBlock
      ..writeln('  - name: ${_yamlString(profile.name)}')
      ..writeln('    steps:');
    for (final step in profile.steps) {
      yamlBlock
        ..writeln('      - name: ${_yamlString(step.name)}')
        ..writeln('        run: ${_yamlString(step.run)}');
    }
    yamlBlock.writeln('    artifact: ${_yamlString(profile.artifact)}');
  }
  if (webKind != null) return _renderWebGuide(projectName, webKind, yamlBlock.toString());
  return '''
# RemoteAppTester — jak zbudować „$projectName”

Ten folder jest przypisany do **RemoteAppTester**: aplikacja buduje z niego instalkę Android (APK)
i wysyła ją na telefon testowy, gdzie jest instalowana i (opcjonalnie) uruchamiana.

## Dla agentów AI pracujących w tym folderze

0. $_alreadyAssigned
1. Utrzymuj poniższy blok `remoteapptester` aktualny: komendy, które budują **aktualny stan**
   projektu do pliku APK, oraz ścieżkę do tego pliku.
2. Zasady bloku:
   - `steps` — kolejne kroki; każdy `run` to **jedna linia** polecenia
     (${Platform.isWindows ? 'cmd.exe na Windows' : 'bash na Linuxie'}), uruchamiana w tym folderze;
   - `artifact` — ścieżka pliku `.apk` względem tego folderu; `*` = dowolna nazwa w katalogu,
     `**` = dowolna głębokość (np. `build/**/app-debug.apk`);
   - kilka wariantów (np. Debug / Release) = kilka pozycji na liście `profiles`;
   - buduj tylko pod architekturę telefonu (Flutter: `--target-platform android-arm64`) —
     bez tego instalka zawiera 3 silniki i jest ~2× większa;
   - bez sekretów (haseł, kluczy, tokenów) w komendach.
3. **Po skończonej pracy daj znać RemoteAppTesterowi.** W tym folderze leży plik
   `$agentSignalFileName` z opisanym wzorem — ustaw w nim:
   ```yaml
   build: true                       # zbuduj i wyślij nową wersję na telefon
   message: "Dodano ekran logowania" # krótko: co zmieniono
   ```
   i zapisz plik. Albo uruchom w tym folderze: `rt sg -m "co zmieniono" --build`.
   RemoteAppTester odczyta sygnał w ciągu kilku sekund, przywróci wzór, oznaczy projekt jako
   „nowe zmiany” na komputerze i telefonie i — jeśli pozwalają opcje projektu (domyślnie tak) —
   zbuduje i wyśle aplikację. `build: false` z samą notatką = tylko informacja, bez builda.
   To tylko sygnał: nie daje dostępu do RemoteAppTestera, a build zawsze idzie
   zatwierdzonymi komendami z aplikacji, nie z tego pliku. Notatka ma być krótka
   (do $maxAgentNoteLength znaków) i bez sekretów — pokazuje się na telefonie.
   Dodaj `--wait`, żeby poczekać na wynik builda (kod wyjścia 0 = wysłane na telefon).
4. **Sam zbudowałeś APK?** Wyślij go na telefon testowy bez builda w RemoteAppTesterze:
   ```sh
   rt push build/app/outputs/flutter-apk/app-debug.apk -m "co zmieniono" --wait --json
   ```
   Bez ścieżki = najnowszy `build/**/*.apk`. Plik spoza tego folderu jest kopiowany do
   `$agentPushFileName`. Przyjmowany jest tylko podpisany `.apk` (np. debug), gdy opcja projektu
   „Agent może wysłać własną instalkę” jest włączona (domyślnie tak). `--installed` czeka też,
   aż telefon potwierdzi instalację.
5. **Wynik** zapisuje RemoteAppTester w `$agentStatusFileName` (JSON: `request`, `action`,
   `state` = queued | running | done | rejected | failed | cancelled, `message`, `devices`
   (telefony, które dostały wersję: `id`, `name`, `online`, `handled`), `log_tail` przy błędzie).
   Odczyt: `rt st` (albo `rt st --json`). Kody wyjścia `--wait`:
   - 0 — wysłane na telefon (z `--installed`: także potwierdzone),
   - 1 — odrzucone lub błąd (przeczytaj `message` i `log_tail`, popraw i spróbuj ponownie),
   - 2 — przekroczony czas,
   - 3 — RemoteAppTester nie odebrał sygnału (nie działa?),
   - 4 — instalka gotowa, ale żaden telefon jej nie dostał (`devices` jest puste: telefon nie jest
     wybrany dla projektu albo instalacja jest wyłączona) — powiedz o tym użytkownikowi,
   - 64 — złe użycie.
6. Zmiany w bloku komend poniżej **nie działają od razu** — użytkownik zatwierdza je
   w aplikacji RemoteAppTester (bezpieczeństwo: nic z tego pliku nie uruchamia się bez jego zgody).
   Nie próbuj zatwierdzać ich sam (np. `rt pr import`) — to decyzja człowieka; poinformuj
   użytkownika, że w RemoteAppTester czeka propozycja komend.
7. Pliki tymczasowe RemoteAppTestera (`.remoteapptester-*`, `$agentGuideFileName`) są wykluczone
   z gita automatycznie (`.git/info/exclude`) — nie musisz zmieniać `.gitignore` projektu.
8. Aplikacja web? Użytkownik ogląda ją na telefonie (podgląd RemoteAppTester) i zgłasza
   problemy — trafiają do `$previewFeedbackFileName` (najnowsze na górze: opis, adres strony,
   konsola JS, zrzut ekranu w `$previewFeedbackDirName/`). Przeczytaj go na początku pracy; po
   poprawce usuń obsłużone wpisy. Po `rt sg` otwarty podgląd sam się odświeża.

## Komendy budowania

$_begin
```yaml
${yamlBlock.toString().trimRight()}
```
$_end
''';
}

/// Wytyczne dla aplikacji web: RemoteAppTester nie buduje APK, tylko uruchamia stronę
/// na komputerze i pokazuje ją na telefonie (podgląd przez Tailscale).
String _renderWebGuide(String projectName, String webKind, String yamlBlock) => '''
# RemoteAppTester — aplikacja web „$projectName” ($webKind)

Ten folder jest przypisany do **RemoteAppTester**. To aplikacja web ($webKind): RemoteAppTester nie buduje
z niej instalki Android (APK), tylko uruchamia ją na tym komputerze i pokazuje na telefonie testowym
(przycisk „Otwórz stronę” w aplikacji RemoteAppTester na telefonie, połączenie przez Tailscale).

## Dla agentów AI pracujących w tym folderze

1. $_alreadyAssigned
2. **Po skończonej pracy daj znać i sprawdź, czy strona się kompiluje.** W tym folderze uruchom:
   ```sh
   rt sg -m "co zmieniono" --build --wait --json
   ```
   RemoteAppTester uruchomi podgląd strony (albo zrestartuje działający), skompiluje ją i poczeka,
   aż odpowie. Gdy aplikacja zakończy działanie bez błędów kompilacji (np. `dotnet watch` po
   restarcie), RemoteAppTester sam uruchomi ją ponownie — nie ponawiaj sygnału na zapas.
   Kod 1 = prawdziwy błąd: przeczytaj `message` i `log_tail` (błędy kompilacji `error CS…`/`RZ…`
   albo wyjątek przy starcie), popraw kod i wyślij sygnał ponownie. Nie kończ pracy, dopóki nie
   dostaniesz kodu 0. Możesz też najpierw sprawdzić kompilację sam (np. `dotnet build`).
3. **Kody wyjścia `--wait`:** 0 strona działa (otwarty podgląd na telefonie sam się odświeżył),
   1 błąd kompilacji, startu albo odmowa, 2 przekroczony czas, 3 RemoteAppTester nie odebrał
   sygnału (nie działa?), 64 złe użycie. **Kodu 4 nie ma w podglądzie web:** strona zawsze pokazuje
   bieżący kod, więc to, że nikt jej teraz nie ogląda, nie jest błędem.
   Bez `--wait` sygnał wraca od razu; wynik później: `rt st --json` (`action: preview`,
   `state` = running | done | failed | rejected, `devices` = telefony z otwartym podglądem, które
   dostały „odśwież” — pusta lista: nikt teraz nie ogląda, `public_url` = adres strony bez tokenu,
   `https` = zaufany certyfikat Tailscale).
4. **Adres publiczny dla aplikacji.** Przy starcie podglądu aplikacja dostaje zmienne:
   `RAT_PUBLIC_URL` / `RAT_PUBLIC_ORIGIN` (np. `https://komputer.tailnet.ts.net:47100`),
   `RAT_PUBLIC_HOST`, `RAT_PUBLIC_PORT` i `RAT_PUBLIC_HTTPS_TRUSTED` (`true` = certyfikat Tailscale).
   Użyj ich do originu i domeny passkey/WebAuthn (RP ID = `RAT_PUBLIC_HOST`), adresów zwrotnych
   i ciasteczek `Secure` — zamiast wpisywać adres na sztywno. Port projektu jest stały.
5. **Sekrety podglądu (hasła do bazy, klucze API) nie idą do repozytorium** ani do
   `launchSettings.json`: `rt env set KLUCZ=wartość` (albo `rt env set KLUCZ` — wartość ze
   standardowego wejścia), `rt env unset KLUCZ`, lista nazw: `rt env`. Wartości są w pliku poza
   repozytorium i trafiają do aplikacji przy starcie podglądu (działający podgląd uruchamia się
   ponownie); nie pojawiają się w logu, statusie ani w folderze projektu. Nie wypisuj ich w logach
   aplikacji.
6. Sam plik sygnału też działa: w `$agentSignalFileName` ustaw `build: true` i `message: "…"`, zapisz plik.
   Notatka (do $maxAgentNoteLength znaków, bez sekretów) pokazuje się na telefonie.
   Użytkownik ogląda stronę na telefonie i zgłasza problemy — trafiają do `$previewFeedbackFileName`
   (najnowsze na górze: opis, adres strony, konsola JS, log serwera, zrzut ekranu w
   `$previewFeedbackDirName/`). Przeczytaj go na początku pracy; po poprawce usuń obsłużone wpisy.
   Pliki `.remoteapptester-*` i `$agentGuideFileName` są wykluczone z gita automatycznie
   (`.git/info/exclude`) — `.gitignore` projektu zostaje bez zmian.
7. Komenda uruchomienia strony pochodzi z RemoteAppTestera (rozpoznana technologia albo wpisana na
   komputerze), nie z tego pliku. Blok komend poniżej dotyczy tylko instalki APK — przy aplikacji web
   nie jest używany. Jeśli projekt ma też dostać aplikację Android (np. opakowanie WebView/TWA),
   uzupełnij blok; użytkownik zatwierdzi go w aplikacji RemoteAppTester.

## Komendy budowania APK (nieużywane w aplikacji web)

$_begin
```yaml
${yamlBlock.trimRight()}
```
$_end
''';

/// Podmienia w istniejącym pliku tylko wytyczne (wszystko przed blokiem
/// komend) na aktualne — blok komend, ewentualna propozycja agenta i to, co
/// po bloku, zostają bez zmian. Zwraca `true`, gdy plik zmieniono.
bool refreshGuideInstructions(Directory projectDir, String projectName) {
  final file = agentGuideFile(projectDir);
  try {
    if (!file.existsSync() || file.lengthSync() > _maxGuideBytes) return false;
    final text = file.readAsStringSync();
    final at = text.indexOf(_begin);
    if (at < 0) return false;
    final fresh = renderAgentGuide(projectName, const [], webKind: webAppKindOf(projectDir));
    final updated = fresh.substring(0, fresh.indexOf(_begin)) + text.substring(at);
    if (updated == text) return false;
    file.writeAsStringSync(updated);
    return true;
  } on FileSystemException {
    return false;
  }
}

const _pointerBegin = '<!-- remoteapptester:agents:begin -->';
const _pointerEnd = '<!-- remoteapptester:agents:end -->';

/// Pliki instrukcji, które agenci AI czytają sami przy starcie pracy w folderze
/// (Claude Code: CLAUDE.md; Codex, Cursor i inni: AGENTS.md).
const agentInstructionFiles = ['CLAUDE.md', 'AGENTS.md'];

String _pointerBlock({String? webKind}) => webKind != null
    ? '''
$_pointerBegin
## RemoteAppTester — po skończonej pracy daj znać

Ten folder to aplikacja web ($webKind), którą RemoteAppTester uruchamia na tym komputerze i pokazuje
na telefonie testowym (podgląd strony, bez instalki APK).
**Gdy skończysz zmiany**, uruchom w tym folderze: `rt sg -m "co zmieniono" --build --wait --json`.
RemoteAppTester skompiluje i uruchomi stronę: kod 0 = działa, a podgląd na telefonie sam się odświeży;
kod 1 = błąd — w wyniku są `message` i `log_tail` (błędy kompilacji), popraw je i wyślij sygnał ponownie.
Folder jest już przypisany: nie potrzebujesz `sudo` ani `rt a`. Wynik ostatniego zlecenia: `rt st --json`.
Sekrety podglądu: `rt env set KLUCZ=wartość` (poza repozytorium); adres strony: zmienna `RAT_PUBLIC_URL`.
Zgłoszenia z telefonu: `.remoteapptester-feedback.md`. Szczegóły: `REMOTEAPPTESTER.md`.
$_pointerEnd
'''
    : '''
$_pointerBegin
## RemoteAppTester — po skończonej pracy daj znać

Ten folder jest budowany i instalowany na telefonie testowym przez RemoteAppTester.
**Gdy skończysz zmiany gotowe do przetestowania**, wyślij sygnał: w pliku `.remoteapptester-signal`
w tym folderze ustaw `message` (krótko: co zmieniono) i `build: true`, zapisz plik.
Zamiast tego możesz uruchomić: `rt sg -m "co zmieniono" --build --wait`.
RemoteAppTester sam zbuduje aplikację i wyśle ją na telefon.
Jeśli APK zbudowałeś sam: `rt push <plik.apk> -m "co zmieniono" --wait --json` (kod 0 = wysłane na telefon).
Wynik ostatniego zlecenia: `rt st --json`. Komendy budowania, kody wyjścia i zasady: `REMOTEAPPTESTER.md`.
Folder jest już przypisany: nie potrzebujesz `sudo` ani `rt a`.
$_pointerEnd
''';

/// Pliki z czasów poprzedniej nazwy aplikacji: wytyczne przenosimy z zachowaniem
/// bloku komend i ewentualnej propozycji agenta, stary plik sygnału usuwamy.
void migrateLegacyAgentFiles(Directory projectDir) {
  if (!projectDir.existsSync()) return;
  try {
    final legacyGuide = File(p.join(projectDir.path, 'REMOTETESTER.md'));
    if (legacyGuide.existsSync()) {
      final target = agentGuideFile(projectDir);
      if (!target.existsSync()) {
        target.writeAsStringSync(legacyGuide
            .readAsStringSync()
            .replaceAll('<!-- remotetester:begin -->', _begin)
            .replaceAll('<!-- remotetester:end -->', _end));
      }
      legacyGuide.deleteSync();
    }
    final legacySignal = File(p.join(projectDir.path, '.remotetester-signal'));
    if (legacySignal.existsSync()) legacySignal.deleteSync();
  } on FileSystemException {
    // Plik zajęty albo tylko do odczytu — spróbujemy przy kolejnym starcie.
  }
}

/// Dopisuje (albo aktualizuje) krótki blok o RemoteAppTesterze w CLAUDE.md i
/// AGENTS.md — tworzy pliki, jeśli ich brak. Reszta treści plików zostaje.
void ensureAgentPointers(Directory projectDir) {
  if (!projectDir.existsSync()) return;
  final block = _pointerBlock(webKind: webAppKindOf(projectDir));
  for (final name in agentInstructionFiles) {
    final file = File(p.join(projectDir.path, name));
    try {
      if (FileSystemEntity.typeSync(file.path, followLinks: false) == FileSystemEntityType.link) continue;
      if (!file.existsSync()) {
        file.writeAsStringSync(block);
        continue;
      }
      if (file.lengthSync() > _maxGuideBytes) continue;
      final text = file.readAsStringSync().replaceAll('remotetester:agents:', 'remoteapptester:agents:');
      final start = text.indexOf(_pointerBegin);
      final end = text.indexOf(_pointerEnd);
      final String updated;
      if (start >= 0 && end > start) {
        updated = text.substring(0, start) + block.trimRight() + text.substring(end + _pointerEnd.length);
      } else {
        updated = '${text.trimRight()}\n\n$block';
      }
      if (updated != text) file.writeAsStringSync(updated);
    } on FileSystemException {
      // Plik tylko do odczytu — agent znajdzie wskazówki w REMOTEAPPTESTER.md.
    }
  }
}

/// Odczytuje blok komend z pliku i porównuje go z bazą.
/// [current] — komendy w bazie; [handledHash] — skrót bloku już
/// zaimportowanego albo odrzuconego (nie pytamy o niego drugi raz).
GuideState readAgentGuide(Directory projectDir, {required List<BuildProfile> current, String? handledHash}) {
  final file = agentGuideFile(projectDir);
  if (!file.existsSync()) return const GuideState(GuideStatus.missing);
  try {
    if (file.lengthSync() > _maxGuideBytes) {
      return const GuideState(GuideStatus.invalid, error: 'Plik REMOTEAPPTESTER.md jest za duży.');
    }
    final text = file.readAsStringSync();
    final start = text.indexOf(_begin);
    final end = text.indexOf(_end);
    if (start < 0 || end < start) {
      return const GuideState(GuideStatus.invalid, error: 'Brak bloku komend (znaczniki remoteapptester:begin/end).');
    }
    var block = text.substring(start + _begin.length, end).trim();
    final fence = RegExp(r'^```[a-zA-Z]*\s*\n([\s\S]*?)\n```$').firstMatch(block);
    if (fence != null) block = fence.group(1)!;
    final hash = sha256.convert(utf8.encode(block.replaceAll('\r\n', '\n').trim())).toString();

    final profiles = parseGuideBlock(block);
    if (encodeProfiles(profiles) == encodeProfiles(current) || hash == handledHash) {
      return GuideState(GuideStatus.inSync, hash: hash);
    }
    return GuideState(GuideStatus.proposal, profiles: profiles, hash: hash);
  } on ProfileException catch (e) {
    return GuideState(GuideStatus.invalid, error: e.message);
  } on FileSystemException catch (e) {
    return GuideState(GuideStatus.invalid, error: 'Nie można odczytać pliku: ${e.message}');
  }
}

/// Parsuje blok YAML z `REMOTEAPPTESTER.md`; rzuca [ProfileException].
List<BuildProfile> parseGuideBlock(String block) {
  Object? doc;
  try {
    doc = loadYaml(block);
  } on YamlException catch (e) {
    throw ProfileException('Niepoprawny YAML w bloku komend: ${e.message}');
  }
  if (doc is! YamlMap || doc.keys.any((k) => k != 'profiles') || doc['profiles'] is! YamlList) {
    throw ProfileException('Blok komend musi zawierać wyłącznie listę "profiles".');
  }
  final profiles = <BuildProfile>[];
  for (final raw in doc['profiles'] as YamlList) {
    if (raw is! YamlMap || raw.keys.any((k) => !const {'name', 'steps', 'artifact'}.contains(k))) {
      throw ProfileException('Wariant może mieć tylko pola name, steps, artifact.');
    }
    final steps = raw['steps'];
    if (steps is! YamlList) throw ProfileException('Pole "steps" musi być listą.');
    for (final s in steps) {
      if (s is! YamlMap || s.keys.any((k) => k != 'name' && k != 'run')) {
        throw ProfileException('Krok może mieć tylko pola name i run.');
      }
    }
    profiles.add(BuildProfile.fromJson(jsonDecode(jsonEncode(raw))));
  }
  validateProfiles(profiles);
  return profiles;
}

String _yamlString(String value) => jsonEncode(value); // JSON string = poprawny skalar YAML
