import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Tryb pracy aplikacji okienkowej.
enum AppMode {
  /// Ten komputer buduje projekty i obsługuje telefony (serwer RemoteAppTester).
  host,

  /// Ten komputer odbiera aplikacje z serwera (np. VPS), jak telefon: otwiera strony
  /// w przeglądarce i pobiera instalki.
  receiver,
}

const _uiPath = 'config/ui.json';

Map<String, dynamic> _readUi() {
  try {
    return jsonDecode(File(_uiPath).readAsStringSync()) as Map<String, dynamic>;
  } on Object {
    return {};
  }
}

void _writeUi(void Function(Map<String, dynamic> json) change) {
  try {
    final json = _readUi();
    change(json);
    File(_uiPath)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode(json));
  } on FileSystemException {
    // Nie udało się zapisać — ustawienie działa do zamknięcia aplikacji.
  }
}

/// Zapisany tryb (`config/ui.json`, pole `mode`); `null` = jeszcze nie wybrany.
AppMode? loadAppMode() => AppMode.values.where((m) => m.name == _readUi()['mode']).firstOrNull;

void saveAppMode(AppMode mode) => _writeUi((json) => json['mode'] = mode.name);

/// Ustawienia trybu odbioru (`config/ui.json`, obiekt `receiver`).
class ReceiverPrefs {
  ReceiverPrefs._();

  /// Agent AI zgłosił zmiany w aplikacji web → otwórz stronę w przeglądarce.
  static final openWebOnAgentChange = ValueNotifier<bool>(true);

  /// Po zmianach na otwartej stronie otwórz ją jeszcze raz (nowa karta) zamiast tylko powiadomić.
  static final reopenOnReload = ValueNotifier<bool>(false);

  /// Nowa instalka APK → zainstaluj przez adb (emulator albo telefon na kablu), jeśli jest urządzenie.
  static final installWithAdb = ValueNotifier<bool>(true);

  /// Urządzenie adb wybrane do instalacji (numer seryjny); `null` = pierwsze dostępne.
  static final adbSerial = ValueNotifier<String?>(null);

  static void load() {
    final json = _readUi()['receiver'];
    if (json is! Map) return;
    openWebOnAgentChange.value = json['open_web'] != false;
    reopenOnReload.value = json['reopen_on_reload'] == true;
    installWithAdb.value = json['adb_install'] != false;
    adbSerial.value = json['adb_serial'] as String?;
  }

  static void save() => _writeUi((json) => json['receiver'] = {
        'open_web': openWebOnAgentChange.value,
        'reopen_on_reload': reopenOnReload.value,
        'adb_install': installWithAdb.value,
        if (adbSerial.value != null) 'adb_serial': adbSerial.value,
      });

  static void set<T>(ValueNotifier<T> setting, T value) {
    setting.value = value;
    save();
  }
}
