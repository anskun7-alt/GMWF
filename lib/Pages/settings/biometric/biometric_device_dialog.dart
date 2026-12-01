// lib/pages/settings/biometric/biometric_device_dialog.dart
//
// Add / edit a biometric device (redesign 2026-12-01). Add is a short wizard:
//   1. Find it — scan this PC's network for readers on port 4370, or type the IP.
//   2. Test it — the Python reader connects and reads serial, model and clock.
//   3. Place it — branch, camp (when the branch has camps), used for, name.
// No fake pre-filled values; duplicates (same serial, or same IP in a branch) are refused.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../models/biometric_device_config.dart';
import '../../../services/biometric/biometric_device_rules.dart';
import '../../../services/biometric/biometric_engine.dart';
import '../../../services/branch_directory.dart';
import '../../../services/zkteco_network_service.dart';

Future<BiometricDeviceConfig?> showBiometricDeviceDialog(BuildContext context, {BiometricDeviceConfig? device, String defaultBranch = ''}) {
  return showDialog<BiometricDeviceConfig>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _BiometricDeviceDialog(device: device, defaultBranch: defaultBranch),
  );
}

class _BiometricDeviceDialog extends StatefulWidget {
  const _BiometricDeviceDialog({this.device, this.defaultBranch = ''});
  final BiometricDeviceConfig? device;
  final String defaultBranch;

  @override
  State<_BiometricDeviceDialog> createState() => _BiometricDeviceDialogState();
}

class _BiometricDeviceDialogState extends State<_BiometricDeviceDialog> {
  late final bool _isEdit = widget.device != null;
  late int _step = _isEdit ? 2 : 0;

  late final _ip = TextEditingController(text: widget.device?.ipAddress ?? '');
  late final _port = TextEditingController(text: '${widget.device?.port ?? 4370}');
  late final _key = TextEditingController(text: (widget.device?.commKey ?? 0) == 0 ? '' : '${widget.device!.commKey}');
  late final _name = TextEditingController(text: widget.device?.deviceName ?? '');
  late String _branch = widget.device == null
      ? (BranchDirectory.canonical(widget.defaultBranch) ?? '')
      : BiometricDeviceRules.placeOf(widget.device!).branchId;
  late String _camp = widget.device == null ? '' : BiometricDeviceRules.placeOf(widget.device!).campId;
  late String _purpose = widget.device?.purpose.isNotEmpty == true ? widget.device!.purpose : 'office';

  bool _scanning = false;
  double _scanProgress = 0;
  List<String>? _found;
  bool _testing = false;
  BiometricProbeResult? _probe;
  List<String> _errors = const [];

  @override
  void dispose() {
    for (final c in [_ip, _port, _key, _name]) {
      c.dispose();
    }
    super.dispose();
  }

  int get _portValue => int.tryParse(_port.text.trim()) ?? 4370;
  int get _keyValue => int.tryParse(_key.text.trim()) ?? 0;

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _scanProgress = 0;
      _found = null;
    });
    final found = await BiometricEngine.scanLan(onProgress: (p) {
      if (mounted) setState(() => _scanProgress = p);
    });
    if (mounted) {
      setState(() {
        _scanning = false;
        _found = found;
      });
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _probe = null;
    });
    final r = await BiometricEngine.instance.probe(_ip.text.trim(), port: _portValue, commKey: _keyValue);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _probe = r;
    });
  }

  BiometricDeviceConfig _build() {
    final d = widget.device;
    final serial = (_probe?.ok == true && _probe!.serial.isNotEmpty) ? _probe!.serial : (d?.serialNumber ?? '');
    final base = d ??
        BiometricDeviceConfig(
          deviceId: 'zk_${DateTime.now().millisecondsSinceEpoch}',
          deviceName: '',
          ipAddress: '',
        );
    return base.copyWith(
      deviceName: _name.text.trim(),
      ipAddress: _ip.text.trim(),
      port: _portValue,
      commKey: _keyValue,
      branchId: _branch,
      campId: _camp,
      purpose: _purpose,
      buildingLocation: BiometricDeviceConfig.locationForPurpose(_purpose),
      serialNumber: serial,
      model: _probe?.ok == true ? _probe!.model : null,
      firmware: _probe?.ok == true ? _probe!.firmware : null,
      pollingOwner: 'python',
    );
  }

  Future<void> _save() async {
    final cfg = _build();
    final errors = BiometricDeviceRules.validate(cfg, ZkTecoNetworkService.getAllDevices());
    if (errors.isNotEmpty) {
      setState(() => _errors = errors);
      return;
    }
    await ZkTecoNetworkService.saveDeviceConfig(cfg, oldBranchId: widget.device?.branchId);
    if (mounted) Navigator.pop(context, cfg);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final steps = ['Find', 'Test', 'Place'];
    return AlertDialog(
      title: Row(children: [
        const GModuleTile(icon: GIcons.fingerprint, size: 32),
        const SizedBox(width: Gsp.sp3),
        Expanded(child: Text(_isEdit ? 'Edit device' : 'Add a biometric device')),
      ]),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (!_isEdit) ...[
              Row(children: [
                for (final (i, s) in steps.indexed) ...[
                  CircleAvatar(
                    radius: 11,
                    backgroundColor: i <= _step ? c.brand : c.border,
                    child: Text('${i + 1}', style: GText.caption(i <= _step ? c.onBrand : c.textMuted)),
                  ),
                  const SizedBox(width: Gsp.sp1),
                  Text(s, style: GText.label(i == _step ? c.textPrimary : c.textMuted)),
                  if (i < steps.length - 1) Expanded(child: Divider(indent: Gsp.sp2, endIndent: Gsp.sp2, color: c.border)),
                ],
              ]),
              const SizedBox(height: Gsp.sp4),
            ],
            if (_step == 0) ..._findStep(c),
            if (_step == 1) ..._testStep(c),
            if (_step == 2) ..._placeStep(c),
            if (_errors.isNotEmpty) ...[
              const SizedBox(height: Gsp.sp3),
              for (final e in _errors)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(GIcons.error, size: 16, color: c.danger),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(child: Text(e, style: GText.body2(c.danger))),
                  ]),
                ),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        if (!_isEdit && _step > 0) TextButton(onPressed: () => setState(() => _step--), child: const Text('Back')),
        if (_step < 2)
          FilledButton(
            onPressed: _step == 0
                ? (_ip.text.trim().isEmpty
                    ? null
                    : () {
                        setState(() => _step = 1);
                        _test();
                      })
                : (_probe == null ? null : () => setState(() => _step = 2)),
            child: Text(_step == 1 && _probe?.ok != true ? 'Save without test' : 'Next'),
          )
        else
          FilledButton(onPressed: _save, child: Text(_isEdit ? 'Save' : 'Add device')),
      ],
    );
  }

  List<Widget> _findStep(GComfortColors c) {
    final known = ZkTecoNetworkService.getAllDevices().where((d) => !d.retired).toList();
    return [
      Text('Connect the device to the same network as the branch PC, then find it here or type its IP '
          '(on the device: M/OK → Comm. → Ethernet).', style: GText.body2(c.textSecondary)),
      const SizedBox(height: Gsp.sp3),
      Row(children: [
        Expanded(
          flex: 3,
          child: TextField(
            controller: _ip,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'IP address', hintText: 'e.g. 192.168.1.201'),
          ),
        ),
        const SizedBox(width: Gsp.sp2),
        SizedBox(width: 90, child: TextField(controller: _port, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Port'))),
        const SizedBox(width: Gsp.sp2),
        SizedBox(
          width: 110,
          child: TextField(controller: _key, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Comm key', hintText: 'blank = 0')),
        ),
      ]),
      const SizedBox(height: Gsp.sp3),
      Row(children: [
        OutlinedButton.icon(
          onPressed: _scanning ? null : _scan,
          icon: const Icon(GIcons.search, size: 16),
          label: Text(_scanning ? 'Searching…' : 'Find devices on this network'),
        ),
        if (_scanning) ...[
          const SizedBox(width: Gsp.sp3),
          Expanded(child: LinearProgressIndicator(value: _scanProgress)),
        ],
      ]),
      if (_found != null) ...[
        const SizedBox(height: Gsp.sp2),
        if (_found!.isEmpty)
          Text('No device answered on port 4370. Check the cable / Wi-Fi and the device\'s IP.', style: GText.caption(c.warning))
        else
          for (final ip in _found!)
            Builder(builder: (_) {
              final existing = known.where((d) => d.ipAddress == ip).firstOrNull;
              return ListTile(
                dense: true,
                leading: Icon(GIcons.fingerprint, color: existing == null ? c.brand : c.textMuted),
                title: Text(ip),
                subtitle: Text(existing == null ? 'New device' : 'Already added as "${existing.deviceName}" (${BiometricDeviceRules.placeLabel(existing)})'),
                selected: _ip.text.trim() == ip,
                onTap: () => setState(() => _ip.text = ip),
              );
            }),
      ],
    ];
  }

  List<Widget> _testStep(GComfortColors c) {
    final p = _probe;
    return [
      Text('Testing ${_ip.text.trim()}:$_portValue …', style: GText.body2(c.textSecondary)),
      const SizedBox(height: Gsp.sp3),
      if (_testing) const LinearProgressIndicator(),
      if (p != null && p.ok) ...[
        Row(children: [
          Icon(GIcons.checkCircle, color: c.success),
          const SizedBox(width: Gsp.sp2),
          Text('Connected', style: GText.body1Bold(c.success)),
        ]),
        const SizedBox(height: Gsp.sp2),
        Text(
          'Model: ${p.model.isEmpty ? '—' : p.model}\n'
          'Serial: ${p.serial.isEmpty ? '—' : p.serial}\n'
          'People on device: ${p.users ?? '—'} · punches stored: ${p.records ?? '—'}\n'
          'Clock: ${p.driftSeconds == null ? '—' : (p.driftSeconds!.abs() <= 120 ? 'correct' : 'off by ${p.driftSeconds}s — it will be set automatically')}',
          style: GText.body2(c.textPrimary),
        ),
        Builder(builder: (_) {
          final dup = p.serial.isEmpty
              ? null
              : ZkTecoNetworkService.getAllDevices().where((d) => !d.retired && d.serialNumber == p.serial && d.deviceId != widget.device?.deviceId).firstOrNull;
          if (dup == null) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(top: Gsp.sp2),
            child: Text('This device is already added as "${dup.deviceName}". Edit that one instead.', style: GText.body2(c.danger)),
          );
        }),
      ],
      if (p != null && !p.ok) ...[
        Row(children: [
          Icon(GIcons.error, color: c.danger),
          const SizedBox(width: Gsp.sp2),
          Expanded(child: Text(p.friendlyError, style: GText.body2(c.danger))),
        ]),
        const SizedBox(height: Gsp.sp2),
        Row(children: [
          OutlinedButton(onPressed: _testing ? null : _test, child: const Text('Test again')),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Text('You can still save it; it will show "No reply" until it answers.', style: GText.caption(c.textMuted)),
          ),
        ]),
      ],
    ];
  }

  List<Widget> _placeStep(GComfortColors c) {
    final branches = BranchDirectory.list();
    if (_branch.isNotEmpty && !branches.any((b) => b['id'] == _branch)) {
      branches.add({'id': _branch, 'name': BiometricDeviceRules.branchName(_branch)});
    }
    final camps = _branch.isEmpty ? const <Map<String, String>>[] : BiometricDeviceRules.campsOf(_branch);
    if (_camp.isNotEmpty && !camps.any((m) => m['id'] == _camp)) {
      camps.add({'id': _camp, 'name': BiometricDeviceRules.campName(_branch, _camp)});
    }
    return [
      if (_isEdit) ...[
        Row(children: [
          Expanded(flex: 3, child: TextField(controller: _ip, decoration: const InputDecoration(labelText: 'IP address'))),
          const SizedBox(width: Gsp.sp2),
          SizedBox(width: 90, child: TextField(controller: _port, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Port'))),
          const SizedBox(width: Gsp.sp2),
          SizedBox(width: 110, child: TextField(controller: _key, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Comm key'))),
        ]),
        const SizedBox(height: Gsp.sp3),
      ],
      DropdownButtonFormField<String>(
        initialValue: _branch.isEmpty ? null : _branch,
        decoration: const InputDecoration(labelText: 'Branch'),
        items: [for (final b in branches) DropdownMenuItem(value: b['id'], child: Text(b['name']!))],
        onChanged: (v) => setState(() {
          _branch = v ?? '';
          _camp = '';
        }),
      ),
      if (camps.isNotEmpty) ...[
        const SizedBox(height: Gsp.sp3),
        DropdownButtonFormField<String>(
          key: ValueKey('camp-$_branch'),
          initialValue: _camp,
          decoration: const InputDecoration(labelText: 'Camp'),
          items: [
            const DropdownMenuItem(value: '', child: Text('No camp (branch office)')),
            for (final m in camps) DropdownMenuItem(value: m['id'], child: Text(m['name']!)),
          ],
          onChanged: (v) => setState(() => _camp = v ?? ''),
        ),
      ],
      const SizedBox(height: Gsp.sp3),
      DropdownButtonFormField<String>(
        initialValue: _purpose,
        decoration: const InputDecoration(labelText: 'Used for'),
        items: [
          for (final p in BiometricDeviceConfig.purposes) DropdownMenuItem(value: p, child: Text(BiometricDeviceConfig.purposeLabel(p))),
        ],
        onChanged: (v) => setState(() => _purpose = v ?? _purpose),
      ),
      const SizedBox(height: Gsp.sp3),
      TextField(
        controller: _name,
        decoration: const InputDecoration(labelText: 'Name', hintText: 'e.g. Saddar dispensary — front door'),
      ),
    ];
  }
}
