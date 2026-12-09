import 'package:flutter/material.dart';

import '../../i18n.dart';
import '../../ui/info_page.dart';
import '../receiver_controller.dart';
import 'pairing_view.dart';
import 'receiver_projects_page.dart';
import 'receiver_settings_page.dart';

/// Okno w trybie odbioru: projekty z serwera, ustawienia, informacje.
class ReceiverHomePage extends StatefulWidget {
  const ReceiverHomePage({super.key, required this.controller});
  final ReceiverController controller;

  @override
  State<ReceiverHomePage> createState() => _ReceiverHomePageState();
}

class _ReceiverHomePageState extends State<ReceiverHomePage> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Scaffold(
        body: Column(children: [
          Expanded(
            child: Row(children: [
              NavigationRail(
                selectedIndex: _tab,
                onDestinationSelected: (i) => setState(() => _tab = i),
                labelType: NavigationRailLabelType.all,
                groupAlignment: -0.9,
                destinations: [
                  NavigationRailDestination(
                    icon: const Icon(Icons.apps_outlined),
                    selectedIcon: const Icon(Icons.apps),
                    label: Text(tr('Aplikacje')),
                  ),
                  NavigationRailDestination(
                    icon: const Icon(Icons.settings_outlined),
                    selectedIcon: const Icon(Icons.settings),
                    label: Text(tr('Ustawienia')),
                  ),
                  NavigationRailDestination(
                    icon: const Icon(Icons.info_outline),
                    selectedIcon: const Icon(Icons.info),
                    label: Text(tr('Informacje')),
                  ),
                ],
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: switch (_tab) {
                  0 => c.pairing == null ? PairingView(controller: c) : ReceiverProjectsPage(controller: c),
                  1 => ReceiverSettingsPage(controller: c),
                  _ => const InfoPage(),
                },
              ),
            ]),
          ),
          _StatusBar(controller: c),
        ]),
      ),
    );
  }
}

/// Stan połączenia z serwerem (tekst do paska i ustawień).
(IconData, Color, String) serverStateLabel(ReceiverController c) {
  final address = c.pairing?.address ?? '';
  return switch (c.state) {
    ServerState.unpaired => (Icons.link_off, Colors.grey, tr('Ten komputer nie jest sparowany z serwerem.')),
    ServerState.connecting => (Icons.sync, Colors.grey, tr('Łączę z serwerem {0}…', [address])),
    ServerState.connected => (
        Icons.cloud_done_outlined,
        Colors.green,
        c.hostVersion.isEmpty
            ? tr('Połączono z serwerem {0}', [address])
            : tr('Połączono z serwerem {0} (RemoteAppTester {1})', [address, c.hostVersion])
      ),
    ServerState.offline => (Icons.cloud_off, Colors.orange, tr('Brak połączenia z serwerem {0} — ponawiam co 5 s.', [address])),
    ServerState.unauthorized => (Icons.lock_outline, Colors.red, tr('Serwer odrzucił ten komputer — sparuj go ponownie.')),
    ServerState.certificateChanged => (Icons.gpp_bad_outlined, Colors.red, tr('Certyfikat serwera się zmienił — połączenie przerwane.')),
  };
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.controller});
  final ReceiverController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final (icon, color, text) = serverStateLabel(c);
    final watching = c.previews.length;
    final adb = c.adbTarget;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 6),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis)),
          Text(
            tr('Tryb odbioru   Otwarte strony: {0}   Nowe wersje: {1}   adb: {2}', [
              watching,
              c.deliveriesConnected ? tr('nasłuchuję') : '—',
              adb?.label ?? '—',
            ]),
            style: const TextStyle(fontSize: 12),
          ),
        ]),
      ),
    );
  }
}
