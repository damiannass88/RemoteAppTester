import 'dart:io';

import 'package:path/path.dart' as p;

const _marker = '# RemoteAppTester: pliki tymczasowe (dopisane automatycznie, .gitignore projektu bez zmian)';

/// Wzorce plików RemoteAppTestera w folderze projektu: sygnał, wynik, instalka agenta,
/// zgłoszenia z telefonu (także folder ze zrzutami ekranu), prośby `rt env` i wytyczne.
const gitExcludePatterns = ['.remoteapptester-*', 'REMOTEAPPTESTER.md'];

/// Plik `info/exclude` repozytorium gita w [projectDir] (także worktree i submoduł,
/// gdzie `.git` jest plikiem z `gitdir:`); `null`, gdy folder nie jest repozytorium.
File? gitExcludeFile(Directory projectDir) {
  final dotGit = p.join(projectDir.path, '.git');
  final type = FileSystemEntity.typeSync(dotGit, followLinks: false);
  String? gitDir;
  if (type == FileSystemEntityType.directory) {
    gitDir = dotGit;
  } else if (type == FileSystemEntityType.file) {
    try {
      final line = File(dotGit).readAsLinesSync().firstWhere((l) => l.startsWith('gitdir:'), orElse: () => '');
      if (line.isEmpty) return null;
      gitDir = p.normalize(p.absolute(projectDir.path, line.substring('gitdir:'.length).trim()));
      // Worktree: wspólne `info/exclude` jest w głównym repozytorium (plik `commondir`).
      final common = File(p.join(gitDir, 'commondir'));
      if (common.existsSync()) gitDir = p.normalize(p.absolute(gitDir, common.readAsStringSync().trim()));
    } on FileSystemException {
      return null;
    }
  }
  if (gitDir == null || !Directory(gitDir).existsSync()) return null;
  return File(p.join(gitDir, 'info', 'exclude'));
}

/// Dopisuje [gitExcludePatterns] do `.git/info/exclude` (lokalnie, bez zmiany `.gitignore`
/// projektu i bez commitów). `true`, gdy plik zmieniono. Brak repozytorium albo uprawnień
/// = nic nie robi.
bool ensureGitExclude(Directory projectDir) {
  final file = gitExcludeFile(projectDir);
  if (file == null) return false;
  try {
    if (FileSystemEntity.typeSync(file.path, followLinks: false) == FileSystemEntityType.link) return false;
    final text = file.existsSync() ? file.readAsStringSync() : '';
    final lines = text.split(RegExp(r'\r?\n')).map((l) => l.trim()).toSet();
    final missing = gitExcludePatterns.where((pattern) => !lines.contains(pattern)).toList();
    if (missing.isEmpty) return false;
    file.parent.createSync(recursive: true);
    final prefix = text.isEmpty || text.endsWith('\n') ? '' : '\n';
    final header = lines.contains(_marker) ? '' : '\n$_marker\n';
    file.writeAsStringSync('$text$prefix$header${missing.join('\n')}\n');
    return true;
  } on FileSystemException {
    return false;
  }
}
