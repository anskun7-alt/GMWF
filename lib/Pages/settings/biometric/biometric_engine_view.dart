// lib/pages/settings/biometric/biometric_engine_view.dart
//
// Attendance devices › Reader service: the program on this PC that reads the fingerprint
// machines (Python + pyzk). Simplified 2026-12-09 (user: "really overwhelming … make it
// simple so a non-tech can understand"): one plain status at the top with one button, one
// card per machine in plain words, and the technical facts and the raw log folded away under
// "Technical details" for whoever fixes the PC. Same engine calls as before.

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
  bool _showDetails = false;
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
    final env = _env;
    final status = _engine.status;
    final devices = (status['devices'] as List?)?.whereType<Map>().toList() ?? const [];
    final missingLibrary = env != null && (env['installed'] != true || env['hasPyzk'] != true);

    return ListView(
      padding: EdgeInsets.zero,
      children: [
        _hero(devices, missingLibrary, status),
        const SizedBox(height: Gsp.sp4),
        if (_engine.isReaderPc) ...[
          Text('Machines', style: GText.body1Bold(context.comfort.textPrimary)),
          const SizedBox(height: Gsp.sp2),
          if (devices.isEmpty)
            _plainCard(GIcons.time, 'Waiting for the first read', 'The first read starts within a minute after the service starts.')
          else
            Wrap(spacing: Gsp.sp3, runSpacing: Gsp.sp3, children: [for (final d in devices) _DeviceCard(d: d)]),
          const SizedBox(height: Gsp.sp4),
        ],
        _detailsToggle(),
        if (_showDetails) ...[
          const SizedBox(height: Gsp.sp3),
          _details(env, status),
          const SizedBox(height: Gsp.sp3),
          SizedBox(height: 380, child: _log()),
        ],
      ],
    );
  }

  // ── The one status line at the top ────────────────────────────────────────

  Widget _hero(List<Map> devices, bool missingLibrary, Map status) {
    final c = context.comfort;
    final bad = devices.where((d) => d['ok'] != true).length;
    final IconData icon;
    final Color tone;
    final String title;
    final String text;
    Widget? button;

    if (!_engine.isReaderPc) {
      icon = GIcons.info;
      tone = c.info;
      title = 'This PC does not read the machines';
      text = 'Another PC of the branch (normally the server PC) reads them. Nothing to do here.';
    } else if (missingLibrary) {
      icon = GIcons.warning;
      tone = c.warning;
      title = 'Something is missing on this PC';
      text = 'The part that talks to the machines is not installed. Press Install (needs internet once). '
          'If it fails, ask IT to reinstall GMWF on this PC.';
      button = FilledButton.icon(
        onPressed: _runner.isRunning ? null : () => _runner.runCustomCommand('pip install pyzk'),
        icon: const Icon(GIcons.download, size: 16),
        label: const Text('Install'),
      );
    } else if (!_engine.running) {
      icon = GIcons.pause;
      tone = c.danger;
      title = 'Stopped — punches are not being read';
      text = 'Press Start. Punches stay safe on the machines and are read once it runs again.';
      button = FilledButton.icon(
        onPressed: () => _engine.ensureState(),
        icon: const Icon(GIcons.play, size: 16),
        label: const Text('Start'),
      );
    } else if (devices.isNotEmpty && bad > 0) {
      icon = GIcons.syncProblem;
      tone = c.danger;
      title = bad == devices.length
          ? 'No machine is answering'
          : '$bad of ${devices.length} machines ${bad == 1 ? 'is' : 'are'} not answering';
      text = 'Check the machine is switched on and its network cable is in. Punches stay safe on the machine.';
    } else {
      icon = GIcons.checkCircle;
      tone = c.success;
      final n = devices.isEmpty ? _engine.devicesForThisPc().length : devices.length;
      title = 'Working — reading $n machine${n == 1 ? '' : 's'}';
      text = 'Punches are read every 2 minutes and sent on by the app. Last read: ${_ago(status['updatedAt'])}.';
    }

    return Container(
      padding: const EdgeInsets.all(Gsp.sp5),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.08),
        borderRadius: Gr.card,
        border: Border.all(color: tone.withValues(alpha: 0.45), width: 1.5),
      ),
      child: Row(children: [
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(color: tone.withValues(alpha: 0.16), shape: BoxShape.circle),
          child: Icon(icon, color: tone, size: 30),
        ),
        const SizedBox(width: Gsp.sp4),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: GText.h3(c.textPrimary)),
            const SizedBox(height: Gsp.sp1),
            Text(text, style: GText.body2(c.textSecondary)),
          ]),
        ),
        if (button != null) ...[const SizedBox(width: Gsp.sp3), button],
      ]),
    );
  }

  Widget _plainCard(IconData icon, String title, String text) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.all(Gsp.sp4),
      decoration: BoxDecoration(color: c.surface, borderRadius: Gr.card, border: Border.all(color: c.border)),
      child: Row(children: [
        Icon(icon, color: c.textMuted),
        const SizedBox(width: Gsp.sp3),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: GText.body2Bold(c.textPrimary)),
            Text(text, style: GText.caption(c.textMuted)),
          ]),
        ),
      ]),
    );
  }

  // ── Technical details (folded away) ───────────────────────────────────────

  Widget _detailsToggle() {
    final c = context.comfort;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        onPressed: () => setState(() => _showDetails = !_showDetails),
        icon: AnimatedRotation(
          turns: _showDetails ? 0.5 : 0,
          duration: const Duration(milliseconds: 150),
          child: Icon(GIcons.chevronDown, color: c.textSecondary),
        ),
        label: Text(_showDetails ? 'Hide technical details' : 'Technical details (for IT)', style: GText.body2Bold(c.textSecondary)),
      ),
    );
  }

  Widget _details(Map<String, dynamic>? env, Map status) {
    return OfficeErpCard(
      expand: false,
      title: 'Technical details',
      actions: [
        if (_engine.running)
          OutlinedButton.icon(onPressed: () => _engine.stop(), icon: const Icon(GIcons.pause, size: 16), label: const Text('Stop')),
        const SizedBox(width: Gsp.sp2),
        OutlinedButton.icon(onPressed: _checkEnv, icon: const Icon(GIcons.refresh, size: 16), label: const Text('Check again')),
      ],
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gsp.sp4, 0, Gsp.sp4, Gsp.sp4),
        child: Wrap(spacing: Gsp.sp6, runSpacing: Gsp.sp3, children: [
          SizedBox(
            width: 380,
            child: OfficeErpFacts(title: 'Service', facts: [
              ('Role', _engine.isReaderPc ? 'Reads the machines' : 'Does not read machines (see Sending)'),
              ('Running', _engine.running ? 'Yes · PID ${_runner.runningPid} · ${_fmt(_runner.uptime)}' : 'No'),
              ('Machines given', '${_engine.devicesForThisPc().length}'),
              ('Punches handed in', '${_engine.punchesIngested} since the app started'),
              ('Last read', _ago(status['updatedAt'])),
            ]),
          ),
          SizedBox(
            width: 380,
            child: OfficeErpFacts(title: 'Python', facts: [
              ('Python', env == null ? 'Checking…' : (env['installed'] == true ? '${env['version']}' : 'Not found')),
              ('Where', '${env?['pythonPath'] ?? '—'}'),
              ('Device library (pyzk)', env == null ? '…' : (env['hasPyzk'] == true ? 'Installed' : 'Missing')),
              ('Service files', '${env?['scriptsDir'] ?? '—'}'),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _log() {
    final c = context.comfort;
    final lines = _runner.lines.where((l) {
      if (_errorsOnly && l.type != TerminalLineType.error && l.type != TerminalLineType.stderr) return false;
      return _filter.isEmpty || l.text.toLowerCase().contains(_filter.toLowerCase());
    }).toList();
    return OfficeErpCard(
      title: 'Service log',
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
        const SizedBox(width: Gsp.sp2),
        TextButton.icon(
          icon: const Icon(GIcons.copy, size: 16),
          label: const Text('Copy'),
          onPressed: () => Clipboard.setData(ClipboardData(text: lines.map((l) => '[${l.formattedTime}] ${l.text}').join('\n'))),
        ),
        TextButton.icon(icon: const Icon(GIcons.delete, size: 16), label: const Text('Clear'), onPressed: _runner.clearLogs),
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
                    child: SelectableText('${l.formattedTime}  ${l.text}', style: GFonts.mono(size: 12, color: color)),
                  );
                },
              ),
      ),
    );
  }

  static String _fmt(Duration d) {
    if (d.inHours > 0) return '${d.inHours} h ${d.inMinutes % 60} min';
    if (d.inMinutes > 0) return '${d.inMinutes} min';
    return '${d.inSeconds} s';
  }

  static String _ago(dynamic iso) {
    final t = DateTime.tryParse('${iso ?? ''}');
    if (t == null) return 'not yet';
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 60) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    return '${d.inHours} h ago';
  }
}

/// One machine in plain words: name, answering or not, what came in / what to check.
class _DeviceCard extends StatelessWidget {
  const _DeviceCard({required this.d});
  final Map d;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final ok = d['ok'] == true;
    final tone = ok ? c.success : c.danger;
    final fresh = d['newPunches'] ?? 0;
    final line = ok
        ? (fresh == 0 ? 'Answering · no new punches' : 'Answering · $fresh new punch${fresh == 1 ? '' : 'es'}')
        : BiometricProbeResult(ok: false, error: '${d['error'] ?? ''}').friendlyError;
    return SizedBox(
      width: 300,
      child: Container(
        padding: const EdgeInsets.all(Gsp.sp4),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: Gr.card,
          border: Border.all(color: ok ? c.border : c.danger.withValues(alpha: 0.5)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: Gr.input),
            child: Icon(GIcons.fingerprint, color: tone),
          ),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${d['name'] ?? d['ip']}', style: GText.body2Bold(c.textPrimary), maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Row(children: [
                Icon(ok ? GIcons.checkCircle : GIcons.error, size: 14, color: tone),
                const SizedBox(width: Gsp.sp1),
                Expanded(child: Text(line, style: GText.caption(ok ? c.textSecondary : c.danger))),
              ]),
              if (!ok) ...[
                const SizedBox(height: Gsp.sp1),
                Text('Check: power on · network cable in · same network as this PC', style: GText.caption(c.textMuted)),
              ],
            ]),
          ),
        ]),
      ),
    );
  }
}
