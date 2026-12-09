import 'package:flutter/material.dart';

import '../app_mode.dart';
import '../i18n.dart';

/// Opis trybów pracy — przy pierwszym uruchomieniu i w ustawieniach.
({IconData icon, String title, String body}) modeInfo(AppMode mode) => switch (mode) {
      AppMode.host => (
          icon: Icons.dns_outlined,
          title: tr('Ten komputer buduje aplikacje'),
          body: tr('Projekty są na tym komputerze. RemoteAppTester buduje je i wysyła na sparowane telefony, a agenci AI zgłaszają zmiany przez pliki w folderze projektu.'),
        ),
      AppMode.receiver => (
          icon: Icons.download_for_offline_outlined,
          title: tr('Odbiór z serwera (VPS)'),
          body: tr('Projekty i agent AI są na serwerze, np. VPS. Ten komputer łączy się z nim jak telefon: otwiera strony aplikacji web w przeglądarce, odbiera instalki Android (i instaluje je w emulatorze przez adb) i może zlecać buildy.'),
        ),
    };

/// Pierwsze uruchomienie: wybór, czy ten komputer buduje, czy odbiera z serwera.
class ModeChoicePage extends StatelessWidget {
  const ModeChoicePage({super.key, required this.onChosen});
  final void Function(AppMode mode) onChosen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(32),
            children: [
              Text(tr('Jak chcesz używać RemoteAppTester na tym komputerze?'), style: theme.textTheme.headlineSmall),
              const SizedBox(height: 8),
              Text(tr('Wybór możesz później zmienić w Ustawieniach.'), style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 24),
              for (final mode in AppMode.values) ...[
                _ModeCard(mode: mode, onTap: () => onChosen(mode)),
                const SizedBox(height: 12),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  const _ModeCard({required this.mode, required this.onTap});
  final AppMode mode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final info = modeInfo(mode);
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(children: [
            Icon(info.icon, size: 40, color: theme.colorScheme.primary),
            const SizedBox(width: 20),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(info.title, style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(info.body),
              ]),
            ),
            const SizedBox(width: 12),
            const Icon(Icons.chevron_right),
          ]),
        ),
      ),
    );
  }
}

/// Przełączenie trybu z ponownym uruchomieniem aplikacji (ustawiane w main.dart).
Future<void> Function(AppMode mode) switchAppModeHandler = (_) async {};

/// Ustawienia → Tryb pracy: bieżący tryb i przełączenie na drugi.
class ModeSwitchSection extends StatelessWidget {
  const ModeSwitchSection({super.key, required this.current, this.warning});
  final AppMode current;

  /// Co przestanie działać po przełączeniu (np. buildy dla telefonów).
  final String? warning;

  @override
  Widget build(BuildContext context) {
    final info = modeInfo(current);
    final other = AppMode.values.firstWhere((m) => m != current);
    final otherInfo = modeInfo(other);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ListTile(
        leading: Icon(info.icon),
        title: Text(info.title),
        subtitle: Text(info.body),
      ),
      Padding(
        padding: const EdgeInsets.only(left: 16),
        child: OutlinedButton.icon(
          icon: Icon(otherInfo.icon),
          label: Text(tr('Przełącz na: {0}', [otherInfo.title])),
          onPressed: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (context) => AlertDialog(
                title: Text(tr('Przełączyć tryb pracy?')),
                content: Text([
                  otherInfo.body,
                  ?warning,
                  tr('RemoteAppTester uruchomi się ponownie. Dane obu trybów zostają — możesz wrócić w każdej chwili.'),
                ].join('\n\n')),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Anuluj'))),
                  FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Przełącz'))),
                ],
              ),
            );
            if (ok == true) await switchAppModeHandler(other);
          },
        ),
      ),
    ]);
  }
}
