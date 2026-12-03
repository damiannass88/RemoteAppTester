import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../i18n.dart';

/// Prośby o zmianę zmiennych środowiska podglądu (`rt env set/unset`) w folderze projektu.
/// RemoteAppTester odczytuje je w ciągu kilku sekund, zapisuje wartości w pliku poza
/// repozytorium ([PreviewEnvStore]) i przywraca tu wzór z samymi NAZWAMI zmiennych.
const previewEnvRequestFileName = '.remoteapptester-env';

const _maxRequestBytes = 64 * 1024;
const _maxValueLength = 16 * 1024;
const _maxVariables = 200;

/// Nazwy zmiennych, których plik env nie może ustawić: zmieniają sposób uruchamiania
/// procesów (powłoka, biblioteki, ścieżki) albo należą do RemoteAppTestera.
const _blockedNames = {
  'PATH', 'HOME', 'SHELL', 'USER', 'LOGNAME', 'IFS', 'ENV', 'BASH_ENV', 'SHELLOPTS', 'BASHOPTS', //
  'PS4', 'PROMPT_COMMAND', 'PORT', 'HOST', 'HOSTNAME', 'BROWSER', 'COMSPEC', 'PATHEXT', 'SYSTEMROOT',
  'REMOTEAPPTESTER_HOME',
};

final _namePattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,127}$');

/// Czytelny powód odrzucenia nazwy zmiennej albo `null`, gdy nazwa jest dozwolona.
String? previewEnvNameProblem(String name) {
  if (!_namePattern.hasMatch(name)) return tr('Niepoprawna nazwa zmiennej: „{0}” (litery, cyfry, _).', [name]);
  final upper = name.toUpperCase();
  if (_blockedNames.contains(upper) ||
      upper.startsWith('LD_') ||
      upper.startsWith('DYLD_') ||
      upper.startsWith('RAT_') ||
      upper.startsWith('BASH_FUNC_')) {
    return tr('Zmiennej {0} nie można ustawić w pliku env podglądu (zastrzeżona).', [name]);
  }
  return null;
}

/// Pliki env podglądów: `<dane RemoteAppTestera>/preview-env/<id projektu>.env`, poza
/// repozytorium. Na Linuxie katalog 700, plik 600 (właściciel: użytkownik usługi).
class PreviewEnvStore {
  PreviewEnvStore(this.dir);

  final Directory dir;

  File fileFor(String projectId) => File(p.join(dir.path, '${projectId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}.env'));

  /// Zmienne projektu (pusta mapa, gdy brak pliku).
  Map<String, String> read(String projectId) {
    final file = fileFor(projectId);
    try {
      if (FileSystemEntity.typeSync(file.path, followLinks: false) != FileSystemEntityType.file) return {};
      return parseEnvFile(file.readAsStringSync());
    } on FileSystemException {
      return {};
    }
  }

  /// Zmienia zmienne projektu; zwraca nazwy zmiennych po zmianie.
  List<String> update(String projectId, {Map<String, String> set = const {}, Iterable<String> unset = const []}) {
    for (final name in [...set.keys, ...unset]) {
      final problem = previewEnvNameProblem(name);
      if (problem != null) throw FormatException(problem);
    }
    for (final value in set.values) {
      if (value.length > _maxValueLength) throw FormatException(tr('Wartość zmiennej jest za długa (najwyżej 16 KB).'));
      if (value.contains('\x00')) throw FormatException(tr('Wartość zmiennej zawiera znak NUL.'));
    }
    final vars = read(projectId)
      ..addAll(set)
      ..removeWhere((k, _) => unset.contains(k));
    if (vars.length > _maxVariables) throw FormatException(tr('Za dużo zmiennych (najwyżej 200).'));
    _write(projectId, vars);
    return vars.keys.toList()..sort();
  }

  void _write(String projectId, Map<String, String> vars) {
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
      _chmod(dir.path, '700');
    }
    final file = fileFor(projectId);
    final tmp = File('${file.path}.tmp');
    if (FileSystemEntity.typeSync(tmp.path, followLinks: false) != FileSystemEntityType.notFound) tmp.deleteSync();
    // Najpierw pusty plik z prawami 600, dopiero potem wartości.
    tmp.writeAsStringSync('');
    _chmod(tmp.path, '600');
    tmp.writeAsStringSync(renderEnvFile(vars));
    if (FileSystemEntity.typeSync(file.path, followLinks: false) == FileSystemEntityType.link) Link(file.path).deleteSync();
    tmp.renameSync(file.path);
  }

  static void _chmod(String path, String mode) {
    if (Platform.isWindows) return; // %APPDATA% użytkownika — dostęp ma tylko on
    try {
      Process.runSync('chmod', [mode, path]);
    } on Object {
      // bez chmod — katalog danych i tak ma prawa 700
    }
  }
}

/// Format `KLUCZ=wartość` (wartość w cudzysłowie JSON, gdy ma znaki specjalne);
/// linie z `#` to komentarze. Wartości z cudzysłowem pojedynczym są dosłowne.
Map<String, String> parseEnvFile(String text) {
  final vars = <String, String>{};
  for (final raw in const LineSplitter().convert(text.replaceFirst('﻿', ''))) {
    var line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('export ')) line = line.substring(7).trimLeft();
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final name = line.substring(0, eq).trim();
    if (!_namePattern.hasMatch(name)) continue;
    var value = line.substring(eq + 1).trim();
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      try {
        value = jsonDecode(value) as String;
      } on Object {
        value = value.substring(1, value.length - 1);
      }
    } else if (value.length >= 2 && value.startsWith("'") && value.endsWith("'")) {
      value = value.substring(1, value.length - 1);
    }
    vars[name] = value;
  }
  return vars;
}

String renderEnvFile(Map<String, String> vars) {
  final buffer = StringBuffer()
    ..writeln('# RemoteAppTester — zmienne środowiska podglądu (poza repozytorium projektu).')
    ..writeln('# Zmiana: rt env set KLUCZ=wartość / rt env unset KLUCZ w folderze projektu.');
  for (final name in vars.keys.toList()..sort()) {
    final value = vars[name]!;
    final plain = RegExp(r'^[A-Za-z0-9_./:@+,=-]*$').hasMatch(value);
    buffer.writeln('$name=${plain ? value : jsonEncode(value)}');
  }
  return buffer.toString();
}

File previewEnvRequestFile(Directory projectDir) => File(p.join(projectDir.path, previewEnvRequestFileName));

/// Prośba agenta o zmianę zmiennych (odczytana z [previewEnvRequestFileName]).
class PreviewEnvRequest {
  const PreviewEnvRequest({required this.request, this.set = const {}, this.unset = const []});
  final String request;
  final Map<String, String> set;
  final List<String> unset;
}

/// Wzór pliku w folderze projektu: same nazwy zmiennych i wynik ostatniej prośby.
String previewEnvTemplate({List<String> names = const [], String? lastRequest, String? result}) =>
    '${const JsonEncoder.withIndent('  ').convert({
      '_info': 'RemoteAppTester: zmienne środowiska podglądu. Wartości są poza repozytorium; '
          'tu widać tylko nazwy. Zmiana: rt env set KLUCZ=wartość, rt env unset KLUCZ, lista: rt env.',
      'names': names,
      'last_request': ?lastRequest,
      'result': ?result,
    })}\n';

/// Zapisuje prośbę (`rt env`, jako wywołujący — bez dostępu do danych RemoteAppTestera).
/// Plik dostaje prawa 640: czyta go tylko autor i grupa usługi; RemoteAppTester usuwa go
/// po kilku sekundach.
File writePreviewEnvRequest(Directory projectDir, PreviewEnvRequest request) {
  final file = previewEnvRequestFile(projectDir);
  final type = FileSystemEntity.typeSync(file.path, followLinks: false);
  if (type == FileSystemEntityType.directory) {
    Directory(file.path).deleteSync(recursive: true);
  } else if (type != FileSystemEntityType.notFound) {
    file.deleteSync();
  }
  final tmp = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
  tmp.writeAsStringSync('');
  if (!Platform.isWindows) {
    try {
      Process.runSync('chmod', ['640', tmp.path]);
    } on Object {
      // zostają prawa z umask
    }
  }
  tmp.writeAsStringSync(jsonEncode({
    'request': request.request,
    if (request.set.isNotEmpty) 'set': request.set,
    if (request.unset.isNotEmpty) 'unset': request.unset,
  }));
  tmp.renameSync(file.path);
  return file;
}

/// Odczytuje plik w folderze projektu: prośbę ([PreviewEnvRequest]) albo `null` (wzór, brak,
/// plik jeszcze zapisywany). Prośbę usuwa od razu — wartości nie zostają w folderze.
PreviewEnvRequest? consumePreviewEnvRequest(Directory projectDir, {Duration settle = const Duration(milliseconds: 500)}) {
  final file = previewEnvRequestFile(projectDir);
  try {
    final type = FileSystemEntity.typeSync(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file) {
      type == FileSystemEntityType.directory ? Directory(file.path).deleteSync(recursive: true) : Link(file.path).deleteSync();
      return null;
    }
    if (DateTime.now().difference(file.lastModifiedSync()) < settle) return null;
    if (file.lengthSync() > _maxRequestBytes) {
      file.deleteSync();
      return const PreviewEnvRequest(request: '');
    }
    final Object? doc;
    try {
      doc = jsonDecode(file.readAsStringSync());
    } on FormatException {
      return null; // wzór uszkodzony albo plik w trakcie zapisu
    }
    if (doc is! Map || doc['request'] is! String) return null; // wzór
    file.deleteSync();
    final id = doc['request'] as String;
    final set = <String, String>{};
    final rawSet = doc['set'];
    if (rawSet is Map) {
      for (final e in rawSet.entries) {
        if (e.key is String && e.value is String) set[e.key as String] = e.value as String;
      }
    }
    final rawUnset = doc['unset'];
    return PreviewEnvRequest(
      request: RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(id) ? id : '',
      set: set,
      unset: rawUnset is List ? rawUnset.whereType<String>().toList() : const [],
    );
  } on FileSystemException {
    return null;
  }
}

/// Przywraca wzór z nazwami zmiennych (bez wartości).
void writePreviewEnvTemplate(Directory projectDir, {required List<String> names, String? lastRequest, String? result}) {
  final file = previewEnvRequestFile(projectDir);
  try {
    final type = FileSystemEntity.typeSync(file.path, followLinks: false);
    if (type == FileSystemEntityType.link) Link(file.path).deleteSync();
    if (type == FileSystemEntityType.directory) Directory(file.path).deleteSync(recursive: true);
    file.writeAsStringSync(previewEnvTemplate(names: names, lastRequest: lastRequest, result: result));
  } on FileSystemException {
    // folder tylko do odczytu
  }
}

/// Wzór z folderu projektu: `(nazwy, ostatnia prośba, wynik)`; `null`, gdy to nie wzór.
({List<String> names, String? lastRequest, String? result})? readPreviewEnvTemplate(Directory projectDir) {
  try {
    final doc = jsonDecode(previewEnvRequestFile(projectDir).readAsStringSync());
    if (doc is! Map || doc.containsKey('request')) return null;
    return (
      names: (doc['names'] as List? ?? const []).whereType<String>().toList(),
      lastRequest: doc['last_request'] as String?,
      result: doc['result'] as String?,
    );
  } on Object {
    return null;
  }
}
