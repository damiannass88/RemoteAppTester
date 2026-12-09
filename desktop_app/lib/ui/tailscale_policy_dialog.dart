import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:remotetester_host/net/tailscale_policy.dart';

import '../i18n.dart';
import 'widgets.dart';

/// Reguły dostępu Tailscale (JSON do panelu) w obu trybach pracy.
///
/// Tryb serwera: ten komputer jest celem, a zaznaczone telefony i komputery w trybie
/// odbioru mogą się z nim łączyć. Tryb odbioru ([receiverMode]): ten komputer łączy się
/// jak telefon z zaznaczonym serwerem ([serverHint] to adres z parowania).
class TailscalePolicyDialog extends StatefulWidget {
  const TailscalePolicyDialog({
    super.key,
    required this.port,
    required this.previewPorts,
    this.receiverMode = false,
    this.serverHint,
    this.loadTailnet = readTailnet,
  });

  final int port;
  final String previewPorts;
  final bool receiverMode;
  final String? serverHint;
  final Future<Tailnet> Function() loadTailnet;

  @override
  State<TailscalePolicyDialog> createState() => _TailscalePolicyDialogState();
}

class _TailscalePolicyDialogState extends State<TailscalePolicyDialog> {
  Tailnet? _tailnet;
  String? _error;
  final _phones = <String>{};
  final _servers = <String>{};
  final _receivers = <String>{};

  @override
  void initState() {
    super.initState();
    widget.loadTailnet().then((t) {
      if (!mounted) return;
      setState(() {
        _tailnet = t;
        _phones.addAll(t.phones.map((d) => d.ip));
        if (widget.receiverMode) {
          final hint = widget.serverHint;
          final server = hint == null ? null : t.find(hint);
          if (server != null) {
            _servers.add(server.ip);
          } else if (t.computers.length == 1) {
            _servers.add(t.computers.single.ip);
          }
        }
      });
    }, onError: (Object e) {
      if (mounted) setState(() => _error = e.toString());
    });
  }

  List<TailnetDevice> _picked(Tailnet t, Set<String> ips) => t.computers.where((d) => ips.contains(d.ip)).toList();

  List<TailnetDevice> _serverList(Tailnet t) => [if (!widget.receiverMode) t.self, ..._picked(t, _servers)];

  String _policy(Tailnet t) => buildTailscalePolicy(
        phones: t.phones.where((d) => _phones.contains(d.ip)).toList(),
        computers: _serverList(t),
        receivers: [if (widget.receiverMode) t.self, ..._picked(t, _receivers)],
        port: widget.port,
        previewPorts: widget.previewPorts,
      );

  @override
  Widget build(BuildContext context) {
    final t = _tailnet;
    return AlertDialog(
      title: Text(tr('Reguły dostępu Tailscale')),
      content: SizedBox(
        width: 640,
        child: _error != null
            ? Text(_error!, style: const TextStyle(color: Colors.red))
            : t == null
                ? const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()))
                : SingleChildScrollView(child: _content(context, t)),
      ),
      actions: [
        if (t != null)
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: _policy(t)));
              if (context.mounted) showInfo(context, tr('Skopiowano JSON.'));
            },
            icon: const Icon(Icons.copy),
            label: Text(tr('Kopiuj JSON')),
          ),
        FilledButton(onPressed: () => Navigator.pop(context), child: Text(tr('Zamknij'))),
      ],
    );
  }

  Widget _check(TailnetDevice d, Set<String> set, {bool showOs = false}) => CheckboxListTile(
        dense: true,
        value: set.contains(d.ip),
        onChanged: (v) => setState(() => v! ? set.add(d.ip) : set.remove(d.ip)),
        title: Text(d.name),
        subtitle: Text('${d.ip}${showOs ? ' · ${d.os}' : ''}${d.online ? tr('  ● online') : ''}'),
      );

  Widget _self(Tailnet t) => CheckboxListTile(
        dense: true,
        value: true,
        onChanged: null,
        title: Text(tr('{0} (ten komputer)', [t.self.name])),
        subtitle: Text(t.self.ip),
      );

  Widget _content(BuildContext context, Tailnet t) {
    final mono = TextStyle(fontFamily: 'Consolas', fontSize: 13, color: Theme.of(context).colorScheme.onSurface);
    final noServer = widget.receiverMode && _servers.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(tr('Pozwala wybranym telefonom i komputerom w trybie odbioru łączyć się z RemoteAppTesterem tylko na porcie {0} (usługa) i {1} (podgląd stron), po TCP. Wklej w panelu Tailscale: Access controls → JSON editor. To zastępuje całą politykę — inne reguły dopisz ręcznie.',
            [widget.port, widget.previewPorts])),
        SectionTitle(tr('Telefony')),
        if (t.phones.isEmpty) Text(tr('Brak telefonów w Tailscale — zaloguj Tailscale na telefonie tym samym kontem.')),
        for (final d in t.phones) _check(d, _phones),
        SectionTitle(tr('Komputery z RemoteAppTesterem')),
        if (!widget.receiverMode) _self(t),
        if (widget.receiverMode && t.computers.isEmpty) Text(tr('Brak innych komputerów w Tailscale — zaloguj Tailscale na serwerze tym samym kontem.')),
        for (final d in t.computers) _check(d, _servers, showOs: true),
        if (noServer)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(tr('Zaznacz serwer, z którym łączy się ten komputer.'), style: const TextStyle(color: Colors.orange)),
          ),
        SectionTitle(tr('Komputery w trybie odbioru (łączą się jak telefon)')),
        if (widget.receiverMode) _self(t),
        if (!widget.receiverMode && t.computers.isEmpty) Text(tr('Brak innych komputerów w Tailscale.')),
        for (final d in t.computers) _check(d, _receivers, showOs: true),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: SelectableText(_policy(t), style: mono),
        ),
      ],
    );
  }
}
