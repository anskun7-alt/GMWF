// lib/pages/settings/biometric/biometric_engine_view.dart
//
// The biometric reader engine (Python + pyzk) on this PC: is Python found, are the
// packages there, is it running, what did it last see per device, and its log.
// Replaces the old "Python Sync Terminal" (no script picker, no stdin box, no
// config.json — the app hands the engine its device list).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../services/biometric/biometric_engine.dart';
import '../../../services/python_runner_service.dart';
import '../../../widgets/erp/office_erp.dart';

class BiometricEngineView extends StatefulWidget {
  const BiometricEngineView({super.key});

  @override
  State<BiometricEngineView> createState() => _BiometricEngineViewState();
}

class _BiometricEngineViewState extends State<BiometricEngineView> {
  final _runner = PythonRunnerService.instance;
  final _engine = BiometricEngine.instance;
  Map<String, dynamic>? _env;
  String _filter = '';
  bool _errorsOnly = false;
  final _scroll = ScrollController();
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _runner.addListener(_changed);
    _engine.addListener(_changed);
    _checkEnv();
    _tick = Timer.periodic(const Duration(seconds: 5), (_) => _engine.refreshStatus());
  }

  @override
  void dispose() {
    _runner.removeListener(_changed);
    _engine.removeListener(_changed);
    _tick?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _checkEnv() async {
    final env = await _runner.checkEnvironment();
    if (mounted) setState(() => _env = env);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final env = _env;
    final status = _engine.status;
    final devices = (status['devices'] as List?)?.whereType<Map>().toList() ?? const [];
    final lines = _runner.lines.where((l) {
      if (_errorsOnly && l.type != TerminalLineType.error && l.type != TerminalLineType.stderr) return false;
      return _filter.isEmpty || l.text.toLowerCase().contains(_filter.toLowerCase());
    }).toList();

    final wide = MediaQuery.sizeOf(context).width >= 1100;
    final left = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      OfficeErpCard(
        expand: false,
        title: 'Reader on this PC',
        actions: [
          if (_engine.running)
            OutlinedButton.icon(
              onPressed: () => _engine.stop(),
              icon: Icon(GIcons.pause, size: 16, color: c.danger),
              label: Text('Stop', style: TextStyle(color: c.danger)),
            )
          else
            FilledButton.icon(
              onPressed: _engine.isReaderPc ? () => _engine.ensureState() : null,
              icon: const Icon(GIcons.play, size: 16),
              label: const Text('Start'),
            ),
          const SizedBox(width: Gsp.sp2),
          IconButton(tooltip: 'Check again', onPressed: _checkEnv, icon: const Icon(GIcons.refresh)),
        ],
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gsp.sp4, 0, Gsp.sp4, Gsp.sp4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            OfficeErpFacts(title: 'Status', facts: [
              ('Role', _engine.isReaderPc ? 'Reads the devices' : 'Does not read devices (see Sync tab)'),
              ('Running', _engine.running ? 'Yes · PID ${_runner.runningPid} · ${_fmt(_runner.uptime)}' : 'No'),
              ('Devices given', '${_engine.devicesForThisPc().length}'),
              ('Punches handed in', '${_engine.punchesIngested} since the app started'),
              ('Last read', _ago(status['updatedAt'])),
            ]),
            OfficeErpFacts(title: 'Python', facts: [
              ('Python', env == null ? 'Checking…' : (env['installed'] == true ? '${env['version']}' : 'Not found')),
              ('Where', '${env?['pythonPath'] ?? '—'}'),
              ('Device library (pyzk)', env == null ? '…' : (env['hasPyzk'] == true ? 'Installed' : 'Missing')),
              ('Engine files', '${env?['scriptsDir'] ?? '—'}'),
            ]),
            if (env != null && env['hasPyzk'] != true) ...[
              const SizedBox(height: Gsp.sp3),
              Row(children: [
                Icon(GIcons.warning, size: 16, color: c.warning),
                const SizedBox(width: Gsp.sp2),
                Expanded(child: Text('The device library is missing. Install it (needs internet once).', style: GText.caption(c.warning))),
                OutlinedButton(
                  onPressed: _runner.isRunning ? null : () async {
                    await _runner.runCustomCommand('pip install pyzk');
                  },
                  child: const Text('Install packages'),
                ),
              ]),
            ],
          ]),
        ),
      ),
      const SizedBox(height: Gsp.sp3),
      OfficeErpCard(
        expand: false,
        title: 'Last result per device',
        child: devices.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(Gsp.sp4),
                child: Text(_engine.isReaderPc ? 'No result yet. The first read starts within a minute.' : 'This PC does not read devices.',
                    style: GText.body2(c.textMuted)),
              )
            : Column(children: [
                for (final d in devices)
                  ListTile(
                    dense: true,
                    leading: Icon(d['ok'] == true ? GIcons.checkCircle : GIcons.error, color: d['ok'] == true ? c.success : c.danger),
                    title: Text('${d['name'] ?? d['ip']}'),
                    subtitle: Text(d['ok'] == true
                        ? '${d['ip']} · ${d['records'] ?? 0} on device · ${d['newPunches'] ?? 0} new · ${d['transport'] ?? ''}'
                        : '${d['ip']} · ${BiometricProbeResult(ok: false, error: '${d['error'] ?? ''}').friendlyError}'),
                  ),
              ]),
      ),
    ]);

    final log = OfficeErpCard(
      title: 'Reader service log',
      toolbar: Row(children: [
        Expanded(
          child: SizedBox(
            height: 36,
            child: TextField(
              onChanged: (v) => setState(() => _filter = v),
              decoration: const InputDecoration(isDense: true, prefixIcon: Icon(GIcons.search, size: 16), hintText: 'Filter log'),
            ),
          ),
        ),
        const SizedBox(width: Gsp.sp2),
        FilterChip(label: const Text('Problems only'), selected: _errorsOnly, onSelected: (v) => setState(() => _errorsOnly = v)),
        IconButton(
          tooltip: 'Copy log',
          icon: const Icon(GIcons.copy),
          onPressed: () => Clipboard.setData(ClipboardData(text: lines.map((l) => '[${l.formattedTime}] ${l.text}').join('\n'))),
        ),
        IconButton(tooltip: 'Clear', icon: const Icon(GIcons.delete), onPressed: _runner.clearLogs),
      ]),
      child: Container(
        color: c.surfaceSunken,
        child: lines.isEmpty
            ? Center(child: Text('Nothing yet.', style: GText.caption(c.textMuted)))
            : ListView.builder(
                controller: _scroll,
                reverse: true,
                padding: const EdgeInsets.all(Gsp.sp3),
                itemCount: lines.length,
                itemBuilder: (_, i) {
                  final l = lines[lines.length - 1 - i];
                  final color = switch (l.type) {
                    TerminalLineType.error || TerminalLineType.stderr => c.danger,
                    TerminalLineType.warning => c.warning,
                    TerminalLineType.success => c.success,
                    TerminalLineType.punch => c.info,
                    TerminalLineType.system => c.textMuted,
                    _ => c.textSecondary,
                  };
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 1),
                    child: SelectableText('${l.formattedTime}  ${l.text}', style: GText.caption(color).copyWith(fontFamily: 'Consolas', fontSize: 12)),
                  );
                },
              ),
      ),
    );

    if (wide) {
      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(width: 460, child: SingleChildScrollView(child: left)),
        const SizedBox(width: Gsp.sp4),
        Expanded(child: log),
      ]);
    }
    return ListView(children: [left, const SizedBox(height: Gsp.sp3), SizedBox(height: 420, child: log)]);
  }

  static String _fmt(Duration d) {
    if (d.inHours > 0) return '${d.inHours} h ${d.inMinutes % 60} min';
    if (d.inMinutes > 0) return '${d.inMinutes} min';
    return '${d.inSeconds} s';
  }

  static String _ago(dynamic iso) {
    final t = DateTime.tryParse('${iso ?? ''}');
    if (t == null) return 'Never';
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 60) return '${d.inSeconds} s ago';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    return '${d.inHours} h ago';
  }
}
