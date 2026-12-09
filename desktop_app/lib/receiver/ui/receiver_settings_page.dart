import 'dart:io';

import 'package:flutter/material.dart';
import 'package:remotetester_host/version.dart';

import '../../app_mode.dart';
import '../../i18n.dart';
import '../../ui/mode_choice_page.dart';
import '../../ui/settings_page.dart';
import '../../ui/widgets.dart';
import '../receiver_controller.dart';
import 'pairing_view.dart';
import 'receiver_home.dart';

/// Ustawienia w trybie odbioru: tryb pracy, serwer, otwieranie aplikacji, wygląd.
class ReceiverSettingsPage extends StatelessWidget {
  const ReceiverSettingsPage({super.key, required this.controller});
  final ReceiverController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final pairing = c.pairing;
    final (icon, color, text) = serverStateLabel(c);
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(tr('Ustawienia'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
        SectionTitle(tr('Tryb pracy')),
        ModeSwitchSection(
          current: AppMode.receiver,
          warning: tr('Ten komputer przestanie odbierać aplikacje z serwera. Parowanie z serwerem zostaje na powrót do trybu odbioru.'),
        ),
        SectionTitle(tr('Serwer')),
        ListTile(
          leading: Icon(icon, color: color),
          title: Text(text),
          subtitle: c.stateDetail == null ? null : SelectableText(c.stateDetail!),
        ),
        if (pairing != null) ...[
          ListTile(
            leading: const Icon(Icons.computer),
            title: Text(tr('Ten komputer na serwerze: „{0}” (id {1})', [pairing.deviceName, pairing.deviceId])),
            subtitle: Text(tr('Odwołanie na serwerze: sudo rt rv {0}', [pairing.deviceId])),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 16),
            child: Wrap(spacing: 8, children: [
              OutlinedButton.icon(onPressed: c.connect, icon: const Icon(Icons.refresh), label: Text(tr('Połącz ponownie'))),
              OutlinedButton.icon(
                onPressed: () => showReceiverPolicyDialog(context, host: pairing.host, port: pairing.port),
                icon: const Icon(Icons.data_object),
                label: Text(tr('Generuj JSON dla Tailscale')),
              ),
              TextButton.icon(
                icon: const Icon(Icons.link_off),
                label: Text(tr('Rozłącz i usuń parowanie')),
                onPressed: () async {
                  if (await confirm(context, tr('Usunąć parowanie z serwerem?'),
                      tr('Ten komputer zapomni dane parowania. Żeby połączyć się znowu, wygeneruj nowy link na serwerze (sudo rt p). Odwołaj też stare parowanie na serwerze: sudo rt rv {0}', [pairing.deviceId]),
                      action: tr('Usuń parowanie'))) {
                    await c.unpair();
                  }
                },
              ),
            ]),
          ),
        ],
        SectionTitle(tr('Otwieranie testowanych aplikacji')),
        ValueListenableBuilder<bool>(
          valueListenable: ReceiverPrefs.openWebOnAgentChange,
          builder: (context, on, _) => SwitchListTile(
            secondary: const Icon(Icons.open_in_browser),
            title: Text(tr('Otwieraj stronę, gdy agent AI zgłosi zmiany')),
            subtitle: Text(tr('Agent kończy pracę poleceniem rt sg na serwerze — strona aplikacji web otworzy się sama w domyślnej przeglądarce.')),
            value: on,
            onChanged: (v) => ReceiverPrefs.set(ReceiverPrefs.openWebOnAgentChange, v),
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: ReceiverPrefs.reopenOnReload,
          builder: (context, on, _) => SwitchListTile(
            secondary: const Icon(Icons.tab),
            title: Text(tr('Po zmianach otwieraj otwartą stronę jeszcze raz')),
            subtitle: Text(tr('Przeglądarki nie da się odświeżyć z zewnątrz: włączone = nowa karta po każdej zmianie; wyłączone = dźwięk i komunikat „odśwież (F5)”.')),
            value: on,
            onChanged: (v) => ReceiverPrefs.set(ReceiverPrefs.reopenOnReload, v),
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: ReceiverPrefs.installWithAdb,
          builder: (context, on, _) => SwitchListTile(
            secondary: const Icon(Icons.install_mobile),
            title: Text(tr('Instaluj nowe wersje Android przez adb')),
            subtitle: Text(tr('Do emulatora Androida albo telefonu na kablu USB (debugowanie USB). Bez urządzenia instalka czeka w folderze.')),
            value: on,
            onChanged: (v) => ReceiverPrefs.set(ReceiverPrefs.installWithAdb, v),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.usb),
          title: Text(c.adb == null ? tr('Nie znaleziono adb (Android SDK Platform-Tools).') : tr('adb: {0}', [c.adb!.path])),
          subtitle: c.adbDevices.isEmpty
              ? Text(tr('Brak urządzenia: uruchom emulator Androida albo podłącz telefon kablem z debugowaniem USB.'))
              : ValueListenableBuilder<String?>(
                  valueListenable: ReceiverPrefs.adbSerial,
                  builder: (context, chosen, _) => Align(
                    alignment: Alignment.centerLeft,
                    child: DropdownButton<String>(
                      value: c.adbTarget?.serial,
                      items: [for (final d in c.adbDevices) DropdownMenuItem(value: d.serial, child: Text(d.label))],
                      onChanged: (v) => ReceiverPrefs.set(ReceiverPrefs.adbSerial, v),
                    ),
                  ),
                ),
          trailing: TextButton(onPressed: c.refreshAdbDevices, child: Text(tr('Odśwież'))),
        ),
        SectionTitle(tr('Praca w tle')),
        AutostartTile(subtitle: tr('Start schowany w zasobniku — od razu połączenie z serwerem i nowe wersje aplikacji.')),
        const AppearanceSettings(),
        SectionTitle(tr('Pliki')),
        ListTile(
          leading: const Icon(Icons.storage),
          title: Text(tr('Dane RemoteAppTester (parowanie zaszyfrowane DPAPI, pobrane instalki)')),
          subtitle: Text(Directory.current.path),
          trailing: TextButton(
            onPressed: () => Process.start('explorer.exe', [Directory.current.path]),
            child: Text(tr('Otwórz')),
          ),
        ),
        SectionTitle(tr('O aplikacji')),
        ListTile(
          leading: const Icon(Icons.new_releases_outlined),
          title: Text(tr('Wersja {0} (testowa)', [hostVersion])),
          subtitle: Text(c.hostVersion.isEmpty ? '' : tr('Serwer: RemoteAppTester {0}', [c.hostVersion])),
        ),
      ],
    );
  }
}
