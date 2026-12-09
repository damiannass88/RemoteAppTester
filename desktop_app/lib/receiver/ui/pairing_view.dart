import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:remotetester_host/config/host_config.dart' show defaultListenPort;
import 'package:remotetester_host/net/tailscale_policy.dart';
import 'package:remotetester_host/preview/preview_manager.dart' show PreviewSettings;

import '../../i18n.dart';
import '../../ui/tailscale_policy_dialog.dart';
import '../../ui/widgets.dart';
import '../receiver_controller.dart';
import '../server_pairing.dart';

/// Nazwa tego komputera w Tailscale (do `rt p` i `rt acl --from`); bez Tailscale — nazwa Windows.
Future<String> thisComputerName() async {
  try {
    return (await readTailnet()).self.name;
  } on Object {
    return Platform.localHostname.toLowerCase();
  }
}

/// Generator reguł Tailscale w trybie odbioru: ten komputer → serwer (jak telefon).
/// [host] i [port] z parowania albo wklejonego linku; bez nich port domyślny.
Future<void> showReceiverPolicyDialog(BuildContext context, {String? host, int? port}) => showDialog<void>(
      context: context,
      builder: (_) => TailscalePolicyDialog(
        receiverMode: true,
        serverHint: host,
        port: port ?? defaultListenPort,
        previewPorts: const PreviewSettings().portRange,
      ),
    );

/// Parowanie z serwerem: link z `rt p` na serwerze, wklejony tutaj.
class PairingView extends StatefulWidget {
  const PairingView({super.key, required this.controller});
  final ReceiverController controller;

  @override
  State<PairingView> createState() => _PairingViewState();
}

class _PairingViewState extends State<PairingView> {
  final _link = TextEditingController();
  String _name = Platform.localHostname.toLowerCase();
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    thisComputerName().then((n) => mounted ? setState(() => _name = n) : null);
  }

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  Future<void> _pair() async {
    final candidate = parsePairingLink(_link.text);
    if (candidate == null) {
      setState(() => _error = tr('To nie jest link parowania RemoteAppTester (zaczyna się od remoteapptester://pair?…).'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.controller.pair(candidate);
    } on Object catch (e) {
      if (mounted) setState(() => _error = e is StateError ? e.message : e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pairCommand = 'sudo rt p "$_name"';
    final aclCommand = 'sudo rt acl --from $_name';
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text(tr('Połącz ten komputer z serwerem RemoteAppTester'), style: theme.textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(tr('Tak samo jak telefon: serwer (np. VPS) daje jednorazowy link, a ten komputer zapamiętuje go w zaszyfrowanym pliku.')),
        SectionTitle(tr('1. Tailscale')),
        Text(tr('Zainstaluj Tailscale na tym komputerze i zaloguj się tym samym kontem co na serwerze.')),
        SectionTitle(tr('2. Reguły dostępu Tailscale')),
        Text(tr('Jeśli w panelu Tailscale masz reguły dostępu (ACL), najpierw dopuść ten komputer do serwera — inaczej połączenie się nie uda. Wygeneruj JSON tutaj albo na serwerze (RemoteAppTester 0.9 lub nowszy) i wklej go w panelu Tailscale: Access controls → JSON editor.')),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.data_object),
            label: Text(tr('Generuj JSON dla Tailscale')),
            onPressed: () {
              final candidate = parsePairingLink(_link.text);
              showReceiverPolicyDialog(context, host: candidate?.host, port: candidate?.port);
            },
          ),
        ),
        const SizedBox(height: 6),
        _Command(aclCommand),
        SectionTitle(tr('3. Link parowania na serwerze')),
        Text(tr('Zaloguj się na serwer (ssh) i wpisz:')),
        const SizedBox(height: 6),
        _Command(pairCommand),
        const SizedBox(height: 6),
        Text(tr('Polecenie pokaże kod QR i pod nim link zaczynający się od remoteapptester://pair. Link jest jednorazowy i ważny kilka minut.')),
        SectionTitle(tr('4. Wklej link')),
        TextField(
          controller: _link,
          minLines: 2,
          maxLines: 4,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: 'remoteapptester://pair?host=…',
            errorText: _error,
            errorMaxLines: 6,
          ),
        ),
        const SizedBox(height: 12),
        Row(children: [
          OutlinedButton.icon(
            icon: const Icon(Icons.content_paste),
            label: Text(tr('Wklej ze schowka')),
            onPressed: () async {
              final data = await Clipboard.getData(Clipboard.kTextPlain);
              if (data?.text != null) setState(() => _link.text = data!.text!.trim());
            },
          ),
          const SizedBox(width: 12),
          FilledButton.icon(
            icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.link),
            label: Text(tr('Połącz')),
            onPressed: _busy ? null : _pair,
          ),
        ]),
      ],
    );
  }
}

class _Command extends StatelessWidget {
  const _Command(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: Row(children: [
          Expanded(child: SelectableText(text, style: const TextStyle(fontFamily: 'Consolas', fontSize: 13))),
          IconButton(
            tooltip: tr('Kopiuj'),
            icon: const Icon(Icons.copy, size: 18),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (context.mounted) showInfo(context, tr('Skopiowano.'));
            },
          ),
        ]),
      );
}
