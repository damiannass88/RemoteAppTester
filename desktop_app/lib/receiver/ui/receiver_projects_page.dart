import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:remotetester_host/generated/remote_tester.pb.dart';

import '../../i18n.dart';
import '../../ui/widgets.dart';
import '../receiver_controller.dart';
import 'receiver_home.dart';

/// Projekty z serwera: lista po lewej, szczegóły i akcje po prawej.
class ReceiverProjectsPage extends StatelessWidget {
  const ReceiverProjectsPage({super.key, required this.controller});
  final ReceiverController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (c.projects.isEmpty) {
      final (icon, color, text) = serverStateLabel(c);
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 48, color: color),
            const SizedBox(height: 12),
            Text(c.state == ServerState.connected ? tr('Na serwerze nie ma jeszcze projektów.') : text, textAlign: TextAlign.center),
            if (c.stateDetail != null && c.state != ServerState.connected) ...[
              const SizedBox(height: 8),
              SelectableText(c.stateDetail!, textAlign: TextAlign.center),
            ],
            if (c.state == ServerState.offline || c.state == ServerState.unauthorized || c.state == ServerState.certificateChanged) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(onPressed: c.connect, icon: const Icon(Icons.refresh), label: Text(tr('Połącz ponownie'))),
            ],
          ]),
        ),
      );
    }
    final selected = c.selected;
    return Row(children: [
      SizedBox(
        width: 300,
        child: ListView(children: [
          for (final p in c.projects)
            ListTile(
              selected: p.projectId == c.selectedId,
              leading: Icon(p.webApp ? Icons.public : Icons.android),
              title: Text(p.displayName, overflow: TextOverflow.ellipsis),
              subtitle: Text(_summary(c, p), overflow: TextOverflow.ellipsis),
              trailing: p.changesPending ? Tooltip(message: tr('Agent AI zgłosił nowe zmiany'), child: const Icon(Icons.auto_awesome, size: 18)) : null,
              onTap: () => c.select(p.projectId),
            ),
        ]),
      ),
      const VerticalDivider(width: 1),
      Expanded(child: selected == null ? const SizedBox() : _ProjectDetail(controller: c, project: selected)),
    ]);
  }

  static String _summary(ReceiverController c, Project p) {
    final preview = c.previews[p.projectId];
    if (preview != null) return preview.running ? tr('Strona otwarta') : tr('Strona się uruchamia…');
    if (p.building) return tr('Buduje… {0}%', [p.progressPercent]);
    if (p.webApp) return p.previewRunning ? tr('Strona działa na serwerze') : (p.previewKind.isEmpty ? tr('Aplikacja web') : p.previewKind);
    return switch (p.lastPhase) {
      BuildPhase.DONE => tr('Ostatni build udany'),
      BuildPhase.FAILED => tr('Ostatni build nieudany'),
      _ => tr('Aplikacja Android'),
    };
  }
}

class _ProjectDetail extends StatelessWidget {
  const _ProjectDetail({required this.controller, required this.project});
  final ReceiverController controller;
  final Project project;

  @override
  Widget build(BuildContext context) {
    final p = project;
    final theme = Theme.of(context);
    final connected = controller.state == ServerState.connected;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(p.displayName, style: theme.textTheme.headlineSmall),
        const SizedBox(height: 4),
        Text(p.webApp ? tr('Aplikacja web{0}', [p.previewKind.isEmpty ? '' : ' · ${p.previewKind}']) : tr('Aplikacja Android'),
            style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
        if (p.agentNote.isNotEmpty || p.changesPending) ...[
          const SizedBox(height: 12),
          Card(
            color: theme.colorScheme.secondaryContainer,
            child: ListTile(
              leading: const Icon(Icons.smart_toy_outlined),
              title: Text(p.changesPending ? tr('Agent AI zgłosił nowe zmiany') : tr('Ostatnia notatka agenta AI')),
              subtitle: p.agentNote.isEmpty
                  ? null
                  : Text('${p.agentNote}${p.agentNoteUnixMs > 0 ? '\n${_time(p.agentNoteUnixMs.toInt())}' : ''}'),
            ),
          ),
        ],
        if (p.specError.isNotEmpty) ...[
          const SizedBox(height: 12),
          Card(
            color: theme.colorScheme.errorContainer,
            child: ListTile(leading: const Icon(Icons.warning_amber), title: Text(p.specError)),
          ),
        ],
        if (!connected)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(serverStateLabel(controller).$3, style: const TextStyle(color: Colors.orange)),
          ),
        if (p.webApp || p.previewAvailable) _WebSection(controller: controller, project: p),
        if (!p.webApp) _AndroidSection(controller: controller, project: p),
      ],
    );
  }
}

String _time(int unixMs) {
  final t = DateTime.fromMillisecondsSinceEpoch(unixMs);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

// ------------------------------------------------------------------ strona web

class _WebSection extends StatelessWidget {
  const _WebSection({required this.controller, required this.project});
  final ReceiverController controller;
  final Project project;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final p = project;
    final s = c.previews[p.projectId];
    final theme = Theme.of(context);
    final connected = c.state == ServerState.connected;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionTitle(tr('Strona')),
      if (!p.previewAvailable)
        Text(tr('Podgląd tej aplikacji jest wyłączony albo serwer nie zna komendy uruchomienia (na serwerze: rt o --preview on).'))
      else ...[
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            onPressed: connected ? () => c.openPreview(p) : null,
            icon: const Icon(Icons.open_in_browser),
            label: Text(s == null ? tr('Otwórz w przeglądarce') : tr('Otwórz jeszcze raz')),
          ),
          if (s != null) ...[
            OutlinedButton.icon(
              onPressed: () => _reportIssue(context, c, p),
              icon: const Icon(Icons.bug_report_outlined),
              label: Text(tr('Zgłoś problem agentowi')),
            ),
            OutlinedButton.icon(
              onPressed: () => c.closePreview(p.projectId),
              icon: const Icon(Icons.close),
              label: Text(tr('Zamknij')),
            ),
          ],
          if (s != null || p.previewRunning)
            TextButton.icon(
              onPressed: connected ? () => c.stopPreview(p.projectId) : null,
              icon: const Icon(Icons.stop_circle_outlined),
              label: Text(tr('Wyłącz stronę na serwerze')),
            ),
        ]),
        const SizedBox(height: 12),
        if (s == null)
          Text(p.previewRunning
              ? tr('Strona działa na serwerze. „Otwórz w przeglądarce” otworzy ją na tym komputerze.')
              : tr('„Otwórz w przeglądarce” uruchomi stronę na serwerze i otworzy ją w domyślnej przeglądarce.'))
        else ...[
          if (s.changedAt != null)
            Card(
              color: theme.colorScheme.tertiaryContainer,
              child: ListTile(
                leading: const Icon(Icons.refresh),
                title: Text(tr('Strona się zmieniła — odśwież kartę w przeglądarce (F5).')),
                trailing: TextButton(onPressed: () => c.reopenPreview(p.projectId), child: Text(tr('Otwórz ponownie'))),
              ),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              s.running ? (s.pinnedTls ? Icons.lock_person_outlined : Icons.lock_outline) : (s.state == PreviewState.PREVIEW_FAILED ? Icons.error_outline : Icons.hourglass_empty),
              color: s.state == PreviewState.PREVIEW_FAILED || s.buildFailed ? Colors.red : (s.running ? Colors.green : null),
            ),
            title: Text(switch (s.state) {
              PreviewState.PREVIEW_RUNNING when s.buildFailed => tr('Kompilacja nie powiodła się — serwer czeka na poprawki.'),
              PreviewState.PREVIEW_RUNNING => tr('Strona działa'),
              PreviewState.PREVIEW_FAILED => tr('Strona nie wystartowała'),
              PreviewState.PREVIEW_STOPPED => tr('Strona wyłączona'),
              _ => tr('Strona się uruchamia…'),
            }),
            subtitle: Text([
              if (s.message.isNotEmpty) s.message,
              if (s.running)
                s.pinnedTls
                    ? tr('Przez lokalny tunel: {0} (certyfikat serwera sprawdzany odciskiem z parowania).', [s.browserUrl!.split('?').first])
                    : tr('HTTPS z certyfikatem Tailscale: {0}', [s.pageUrl]),
            ].join('\n')),
          ),
          _LogView(lines: s.log, title: tr('Log serwera strony')),
        ],
      ],
    ]);
  }

  Future<void> _reportIssue(BuildContext context, ReceiverController c, Project p) async {
    final note = TextEditingController();
    XFile? image;
    final send = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(tr('Zgłoś problem agentowi AI')),
          content: SizedBox(
            width: 520,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Opis trafi do pliku .remoteapptester-feedback.md w folderze projektu na serwerze, skąd czyta go agent.')),
              const SizedBox(height: 12),
              TextField(
                controller: note,
                autofocus: true,
                minLines: 4,
                maxLines: 10,
                decoration: InputDecoration(border: const OutlineInputBorder(), hintText: tr('Co nie działa? Gdzie kliknąć, co się dzieje, czego oczekujesz.')),
              ),
              const SizedBox(height: 12),
              Row(children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.image_outlined),
                  label: Text(image == null ? tr('Dołącz zrzut ekranu…') : image!.name),
                  onPressed: () async {
                    final file = await openFile(acceptedTypeGroups: [
                      XTypeGroup(label: tr('Obrazy'), extensions: const ['png', 'jpg', 'jpeg']),
                    ]);
                    if (file != null) setState(() => image = file);
                  },
                ),
                if (image != null) IconButton(onPressed: () => setState(() => image = null), icon: const Icon(Icons.close)),
              ]),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Anuluj'))),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Wyślij'))),
          ],
        ),
      ),
    );
    if (send != true || !context.mounted) return;
    final text = note.text.trim();
    if (text.isEmpty && image == null) return;
    final bytes = image == null ? null : await File(image!.path).readAsBytes();
    if (bytes != null && bytes.length > 6 * 1024 * 1024) {
      if (context.mounted) showError(context, tr('Zrzut ekranu jest za duży (najwyżej 6 MB).'));
      return;
    }
    if (!context.mounted) return;
    final ok = await runWithProgress(context, tr('Wysyłam zgłoszenie…'), () async {
      await c.reportIssue(p.projectId, text, screenshot: bytes);
      return true;
    });
    if (ok == true && context.mounted) showInfo(context, tr('Zgłoszenie zapisane na serwerze — agent AI je przeczyta.'));
  }
}

// ------------------------------------------------------------------ aplikacja Android

class _AndroidSection extends StatefulWidget {
  const _AndroidSection({required this.controller, required this.project});
  final ReceiverController controller;
  final Project project;

  @override
  State<_AndroidSection> createState() => _AndroidSectionState();
}

class _AndroidSectionState extends State<_AndroidSection> {
  String? _profile;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final p = widget.project;
    final build = c.builds[p.projectId];
    final artifact = c.artifacts[p.projectId];
    final connected = c.state == ServerState.connected;
    final canBuild = connected && p.phoneTriggerAllowed && p.installableOnPhone && (build == null || build.finished) && !p.building;
    final profile = p.profiles.contains(_profile) ? _profile : (p.defaultProfile.isEmpty ? p.profiles.firstOrNull : p.defaultProfile);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionTitle(tr('Budowanie')),
      if (!p.phoneTriggerAllowed)
        Text(tr('Budowanie z telefonów i tego komputera jest wyłączone w opcjach projektu na serwerze. Nowe wersje przyjdą same, gdy zbuduje je agent AI.'))
      else
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (p.profiles.length > 1)
            DropdownButton<String>(
              value: profile,
              items: [for (final name in p.profiles) DropdownMenuItem(value: name, child: Text(name))],
              onChanged: (v) => setState(() => _profile = v),
            ),
          FilledButton.icon(
            onPressed: canBuild ? () => c.startBuild(p, profile: profile) : null,
            icon: const Icon(Icons.build_outlined),
            label: Text(tr('Zbuduj i pobierz')),
          ),
        ]),
      if (p.building && p.activeBuildId.isNotEmpty && build == null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: OutlinedButton.icon(
            onPressed: () => c.watchBuild(p),
            icon: const Icon(Icons.subject),
            label: Text(tr('Pokaż log trwającego builda ({0}%)', [p.progressPercent])),
          ),
        ),
      if (build != null) ...[
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: Text(switch (build.phase) {
              BuildPhase.QUEUED => build.queuePosition > 0 ? tr('W kolejce (pozycja {0})', [build.queuePosition]) : tr('W kolejce'),
              BuildPhase.DONE => tr('Gotowe'),
              BuildPhase.FAILED => tr('Build nieudany'),
              BuildPhase.CANCELLED => tr('Anulowano'),
              _ => tr('Buduje… {0}%', [build.progress]),
            }),
          ),
          if (!build.finished) TextButton(onPressed: () => c.cancelBuild(p.projectId), child: Text(tr('Anuluj build'))),
        ]),
        if (!build.finished) LinearProgressIndicator(value: build.progress > 0 ? build.progress / 100 : null),
        const SizedBox(height: 8),
        _LogView(lines: build.log, title: tr('Log builda')),
      ],
      SectionTitle(tr('Instalka')),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(tr('Wysyłaj nowe wersje na ten komputer')),
        subtitle: Text(tr('Każda nowa wersja (także od agenta AI) przyjdzie tu sama, jak na telefon.')),
        value: p.deliversToThisPhone,
        onChanged: connected
            ? (v) async {
                try {
                  await c.setDeliverHere(p, v);
                } on Object catch (e) {
                  if (context.mounted) showError(context, describeError(e));
                }
              }
            : null,
      ),
      Wrap(spacing: 8, runSpacing: 8, children: [
        if (p.lastArtifactBuildId.isNotEmpty)
          OutlinedButton.icon(
            onPressed: connected && !(artifact?.busy ?? false) ? () => c.fetchBuild(p.projectId, p.displayName, p.lastArtifactBuildId, install: false) : null,
            icon: const Icon(Icons.download),
            label: Text(tr('Pobierz ostatnią wersję')),
          ),
        if (artifact?.file != null) ...[
          FilledButton.icon(
            onPressed: artifact!.busy ? null : () => c.installWithAdb(p.projectId),
            icon: const Icon(Icons.install_mobile),
            label: Text(c.adbTarget == null ? tr('Zainstaluj przez adb') : tr('Zainstaluj na: {0}', [c.adbTarget!.label])),
          ),
          OutlinedButton.icon(
            onPressed: () => Process.start('explorer.exe', ['/select,', artifact.file!.path]),
            icon: const Icon(Icons.folder_open),
            label: Text(tr('Pokaż w folderze')),
          ),
        ],
      ]),
      if (artifact != null) ...[
        const SizedBox(height: 8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(switch (artifact.stage) {
            ArtifactStage.downloading => Icons.downloading,
            ArtifactStage.installing => Icons.install_mobile,
            ArtifactStage.installed => Icons.check_circle,
            ArtifactStage.failed => Icons.error_outline,
            ArtifactStage.downloaded => Icons.inventory_2_outlined,
          }, color: artifact.stage == ArtifactStage.failed ? Colors.red : (artifact.stage == ArtifactStage.installed ? Colors.green : null)),
          title: Text(switch (artifact.stage) {
            ArtifactStage.downloading => artifact.total > 0
                ? tr('Pobieram… {0} / {1} MB', [_mb(artifact.bytes), _mb(artifact.total)])
                : tr('Pobieram… {0} MB', [_mb(artifact.bytes)]),
            ArtifactStage.downloaded => tr('Pobrano'),
            ArtifactStage.installing => tr('Instaluję przez adb…'),
            ArtifactStage.installed => tr('Zainstalowano'),
            ArtifactStage.failed => tr('Nie udało się'),
          }),
          subtitle: Text([if (artifact.message != null) artifact.message!, if (artifact.file != null) artifact.file!.path].join('\n')),
        ),
      ],
      if (c.adb == null)
        Text(tr('Instalacja na Windows: zainstaluj Android Studio (emulator) albo Android SDK Platform-Tools — RemoteAppTester sam znajdzie adb. Bez tego instalka czeka w folderze.'),
            style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
    ]);
  }

  static String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);
}

// ------------------------------------------------------------------ log

class _LogView extends StatelessWidget {
  const _LogView({required this.lines, required this.title});
  final List<String> lines;
  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shown = lines.length > 400 ? lines.sublist(lines.length - 400) : lines;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(tr('{0} ({1} linii)', [title, lines.length])),
      initiallyExpanded: true,
      children: [
        Container(
          height: 300,
          width: double.infinity,
          padding: const EdgeInsets.all(8),
          color: scheme.surfaceContainerHighest,
          child: SingleChildScrollView(
            reverse: true,
            child: SelectableText(shown.join('\n'), style: TextStyle(fontFamily: 'Consolas', fontSize: 12, color: scheme.onSurface)),
          ),
        ),
      ],
    );
  }
}
