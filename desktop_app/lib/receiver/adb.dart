import 'dart:io';

/// Urządzenie Android widoczne dla `adb` (emulator albo telefon na kablu USB).
class AdbDevice {
  const AdbDevice(this.serial, this.model);
  final String serial;
  final String model;
  bool get isEmulator => serial.startsWith('emulator-');
  String get label => model.isEmpty ? serial : '$model ($serial)';
}

/// Instalka APK z serwera na Windows: `adb install` do emulatora Androida albo
/// telefonu na kablu. Bez adb instalka zostaje w folderze do ręcznego użycia.
class Adb {
  Adb._(this.path);

  final String path;

  /// adb z PATH albo z typowego miejsca Android SDK (Android Studio).
  static Adb? find() {
    final env = Platform.environment;
    final candidates = <String>[
      for (final root in [env['ANDROID_HOME'], env['ANDROID_SDK_ROOT'], if (env['LOCALAPPDATA'] != null) '${env['LOCALAPPDATA']}\\Android\\Sdk'])
        if (root != null && root.isNotEmpty) '$root\\platform-tools\\adb.exe',
      for (final dir in (env['PATH'] ?? '').split(';'))
        if (dir.trim().isNotEmpty) '${dir.trim()}\\adb.exe',
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return Adb._(c);
    }
    return null;
  }

  /// Urządzenia gotowe do instalacji (stan `device`, bez `unauthorized`/`offline`).
  Future<List<AdbDevice>> devices() async {
    final r = await Process.run(path, ['devices', '-l']).timeout(const Duration(seconds: 15));
    if (r.exitCode != 0) return const [];
    return parseAdbDevices('${r.stdout}');
  }

  /// `adb install -r` (aktualizacja z zachowaniem danych aplikacji).
  Future<void> install(String serial, File apk) async {
    final r = await Process.run(path, ['-s', serial, 'install', '-r', apk.path]).timeout(const Duration(minutes: 5));
    final out = '${r.stdout}\n${r.stderr}'.trim();
    if (r.exitCode != 0 || !out.contains('Success')) {
      throw AdbException(out.split('\n').where((l) => l.trim().isNotEmpty).lastOrNull ?? 'adb install: ${r.exitCode}');
    }
  }
}

class AdbException implements Exception {
  AdbException(this.message);
  final String message;
  @override
  String toString() => message;
}

List<AdbDevice> parseAdbDevices(String output) {
  final devices = <AdbDevice>[];
  for (final line in output.split('\n')) {
    final parts = line.trim().split(RegExp(r'\s+'));
    if (parts.length < 2 || parts[1] != 'device') continue;
    final model = parts.where((p) => p.startsWith('model:')).firstOrNull?.substring(6).replaceAll('_', ' ') ?? '';
    devices.add(AdbDevice(parts[0], model));
  }
  return devices;
}
