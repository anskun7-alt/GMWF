// lib/pages/settings/biometric/biometric_devices_page.dart
//
// Biometric devices — one page, Office ERP kit (redesign 2026-12-01,
// docs/BIOMETRIC_REDESIGN_PLAN_2026-12-01.md §4). Tabs:
//   Devices · PINs · Punches · Sync · Engine · Setup guide
// Devices are read only by the Python engine on the branch's reader PC; this page shows
// what it found, and lets admins add (wizard), edit and retire devices (never delete).

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../../../models/biometric_credential.dart';
import '../../../models/biometric_device_config.dart';
import '../../../services/biometric/biometric_device_rules.dart';
import '../../../services/biometric/biometric_engine.dart';
import '../../../services/biometric/biometric_sync.dart';
import '../../../services/branch_directory.dart';
import '../../../services/finance_local_storage.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/python_runner_service.dart';
import '../../../services/role_simulator_service.dart';
import '../../../services/zkteco_network_service.dart';
import '../../../utils/debounced_box_listenable.dart';
import '../../../widgets/erp/office_erp.dart';
import '../../madrassa/utils/madrassa_local_storage.dart';
import 'biometric_device_dialog.dart';
import 'biometric_engine_view.dart';
import 'biometric_setup_guide.dart';

/// Who may add / edit / retire devices and change who reads them.
bool biometricCanManage({String? role}) {
  var r = (role ?? '').toLowerCase().trim();
  if (RoleSimulatorService.isSimulating) {
    r = RoleSimulatorService.activeSimulationRole.value?.toLowerCase().trim() ?? r;
  }
  if (r.isEmpty) r = LocalStorageService.getActiveUserRole().toLowerCase().trim();
  if (r == 'server') return true;
  const allowed = ['hq', 'admin', 'superadmin', 'ceo', 'chairman', 'director'];
  return allowed.any((a) => r == a || r.contains(a));
}

String biometricAgo(DateTime? t) {
  if (t == null) return 'Never';
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 60) return 'Just now';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return DateFormat('d MMM, h:mm a').format(t);
}

class BiometricDevicesPage extends StatefulWidget {
  const BiometricDevicesPage({super.key, this.branchId = '', this.currentUserRole, this.onBack, this.initialTab = 0, this.tab, this.onTabChanged});
  final String branchId;
  final String? currentUserRole;
  final VoidCallback? onBack;
  final int initialTab;

  /// Set by a host that picks the page itself (server screen sidebar, 2026-12-09): the page
  /// then shows no tabs of its own, and [onTabChanged] asks the host to switch.
  final int? tab;
  final ValueChanged<int>? onTabChanged;

  @override
  State<BiometricDevicesPage> createState() => _BiometricDevicesPageState();
}

class _BiometricDevicesPageState extends State<BiometricDevicesPage> {
  late int _ownTab = widget.initialTab;
  int get _tab => widget.tab ?? _ownTab;
  void _go(int i) => widget.onTabChanged != null ? widget.onTabChanged!(i) : setState(() => _ownTab = i);
  final _search = TextEditingController();
  String _query = '';
  String _branchFilter = '';
  String _statusFilter = 'active';
  String? _selectedId;

  // PINs
  final _pinSearch = TextEditingController();
  String _pinQuery = '';
  String _pinKind = 'all';
  String _pinState = 'all';
  String? _selectedPinKey;
  bool _busy = false;

  // Punches
  final List<Map<String, dynamic>> _punches = [];
  StreamSubscription? _punchSub;

  bool get _canManage => biometricCanManage(role: widget.currentUserRole);

  String get _pageBranch {
    final b = BranchDirectory.canonical(widget.branchId);
    if (b != null) return b;
    return BiometricEngine.instance.readerBranch;
  }

  @override
  void initState() {
    super.initState();
    _branchFilter = _pageBranch;
    BiometricEngine.instance.addListener(_refresh);
    PythonRunnerService.instance.addListener(_refresh);
    unawaited(_init());
    _punches.addAll(ZkTecoNetworkService.getRecentPunchesToday());
    _punchSub = ZkTecoNetworkService.punchStream.listen((p) {
      if (!mounted) return;
      setState(() {
        _punches.removeWhere((x) => x['id'] == p['id']);
        _punches.insert(0, p);
        if (_punches.length > 300) _punches.removeLast();
      });
    });
  }

  Future<void> _init() async {
    for (final b in [
      LocalStorageService.biometricDevicesBox,
      LocalStorageService.biometricCredentialsBox,
      LocalStorageService.unmappedPunchesBox,
    ]) {
      try {
        await LocalStorageService.ensureBoxOpen(b);
      } catch (e, st) { logQuiet(e, st, 'biometric_devices_page#1'); }
    }
    final branch = _pageBranch;
    unawaited(ZkTecoNetworkService.syncBiometricDevicesFromFirestore(branchId: branch.isEmpty ? null : branch).then((_) => _refresh()));
    unawaited(ZkTecoNetworkService.syncBiometricCredentialsFromFirestore(branchId: branch.isEmpty ? null : branch));
    unawaited(BiometricEngine.instance.refreshStatus());
    if (mounted) setState(() {});
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    BiometricEngine.instance.removeListener(_refresh);
    PythonRunnerService.instance.removeListener(_refresh);
    _punchSub?.cancel();
    _search.dispose();
    _pinSearch.dispose();
    super.dispose();
  }

  void _toast(String msg, {bool error = false}) {
    final c = context.comfort;
    toast.AppToast.fromSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? c.danger : null,
    ));
  }

  // ── data ────────────────────────────────────────────────────────────────

  List<BiometricDeviceConfig> get _allDevices => ZkTecoNetworkService.getAllDevices();

  List<BiometricDeviceConfig> _visibleDevices(List<BiometricDeviceConfig> all) {
    final q = _query.toLowerCase();
    return all.where((d) {
      if (_branchFilter.isNotEmpty && BiometricDeviceRules.placeOf(d).branchId != _branchFilter) return false;
      final st = BiometricDeviceRules.statusOf(d);
      if (_statusFilter == 'active' && d.retired) return false;
      if (_statusFilter == 'retired' && !d.retired) return false;
      if (_statusFilter == 'problem' && (d.retired || st == 'Online')) return false;
      if (q.isEmpty) return true;
      return d.deviceName.toLowerCase().contains(q) ||
          d.ipAddress.contains(q) ||
          d.serialNumber.toLowerCase().contains(q) ||
          BiometricDeviceRules.placeLabel(d).toLowerCase().contains(q);
    }).toList();
  }

  Color _statusColor(String s) {
    final c = context.comfort;
    return switch (s) {
      'Online' => c.success,
      'No reply' => c.danger,
      'Retired' => c.textMuted,
      'Paused' => c.warning,
      _ => c.info,
    };
  }

  // ── build ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final devicesBox = Hive.isBoxOpen(LocalStorageService.biometricDevicesBox) ? Hive.box(LocalStorageService.biometricDevicesBox) : null;
    if (devicesBox == null) return const GmwfLoading(message: 'Loading devices…');
    return ValueListenableBuilder(
      valueListenable: DebouncedBoxListenable.shared(devicesBox),
      builder: (context, _, _) {
        final all = _allDevices;
        final active = all.where((d) => !d.retired).toList();
        final scoped = _branchFilter.isEmpty ? active : active.where((d) => BiometricDeviceRules.placeOf(d).branchId == _branchFilter).toList();
        final online = scoped.where((d) => BiometricDeviceRules.statusOf(d) == 'Online').length;
        final noReply = scoped.where((d) => BiometricDeviceRules.statusOf(d) == 'No reply').length;
        final dupGroups = BiometricDeviceRules.duplicateGroups(scoped);
        final unknown = ZkTecoNetworkService.getUnmappedPunches();
        final unknownPins = unknown.map((u) => u['pin']?.toString() ?? '').where((p) => p.isNotEmpty).toSet().length;
        final c = context.comfort;

        final page = OfficeErpPage(
          title: 'Attendance devices',
          subtitle: 'ZKTeco fingerprint readers · read by the branch PC on port 4370',
          icon: GIcons.fingerprint,
          breadcrumbs: const ['Account', 'Attendance'],
          onBack: widget.onBack ?? (Navigator.of(context).canPop() ? () => Navigator.of(context).maybePop() : null),
          actions: [
            OutlinedButton.icon(
              onPressed: () async {
                await ZkTecoNetworkService.syncAllDevices();
                _toast(BiometricEngine.instance.isReaderPc ? 'Reading the devices now…' : 'This PC does not read devices; the branch PC does.');
              },
              icon: const Icon(GIcons.refresh, size: 16),
              label: const Text('Read now'),
            ),
            if (_canManage)
              FilledButton.icon(
                onPressed: () => _openDeviceDialog(),
                icon: const Icon(GIcons.add, size: 16),
                label: const Text('Add device'),
              ),
          ],
          tabs: widget.tab != null ? null : OfficeErpTabs(
            labels: const ['Devices', 'PINs', 'Punches', 'Sending', 'Reader service', 'Setup guide'],
            icons: const [GIcons.fingerprint, GIcons.users, GIcons.history, GIcons.sync, GIcons.cpu, GIcons.info],
            counts: [scoped.length, unknownPins == 0 ? null : unknownPins, null, null, null, null],
            selected: _tab,
            onChanged: _go,
          ),
          stats: _tab == 0
              ? OfficeErpStatStrip([
                  OfficeErpStat(label: 'Devices', value: '${scoped.length}', icon: GIcons.fingerprint),
                  OfficeErpStat(label: 'Online', value: '$online', color: c.success, icon: GIcons.checkCircle),
                  OfficeErpStat(
                    label: 'No reply',
                    value: '$noReply',
                    color: noReply > 0 ? c.danger : null,
                    icon: GIcons.syncProblem,
                    onTap: () => setState(() => _statusFilter = 'problem'),
                  ),
                  OfficeErpStat(label: 'Duplicates', value: '${dupGroups.length}', color: dupGroups.isNotEmpty ? c.warning : null, icon: GIcons.copy),
                  OfficeErpStat(
                    label: 'Unknown PINs',
                    value: '$unknownPins',
                    color: unknownPins > 0 ? c.warning : null,
                    icon: GIcons.warning,
                    onTap: () => _go(1),
                  ),
                ])
              : null,
          banner: _readerBanner(),
          child: switch (_tab) {
            0 => _devicesTab(all, dupGroups),
            1 => _pinsTab(unknown),
            2 => _punchesTab(),
            3 => _BiometricSyncTab(canManage: _canManage, onToast: _toast),
            4 => const BiometricEngineView(),
            _ => const BiometricSetupGuide(),
          },
        );
        return page;
      },
    );
  }

  Widget _readerBanner() {
    final c = context.comfort;
    final e = BiometricEngine.instance;
    final reader = e.isReaderPc;
    final running = e.running;
    final branch = BiometricDeviceRules.branchName(e.readerBranch);
    final String text;
    final Color tone;
    if (!reader) {
      text = 'This PC shows attendance. The devices are read by the branch server PC (or the PC chosen as reader under Sending).';
      tone = c.info;
    } else if (running) {
      text = 'This PC reads the $branch devices (${e.devicesForThisPc().length}) every 2 minutes and uploads the punches.';
      tone = c.success;
    } else {
      text = 'This PC should read the $branch devices, but the reader is not running. Open Reader service.';
      tone = c.danger;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.08),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        Icon(reader ? (running ? GIcons.checkCircle : GIcons.error) : GIcons.info, size: 16, color: tone),
        const SizedBox(width: Gsp.sp2),
        Expanded(child: Text(text, style: GText.caption(c.textSecondary))),
        if (reader && !running)
          TextButton(onPressed: () => _go(4), child: const Text('Open Reader service')),
      ]),
    );
  }

  // ── Devices tab ─────────────────────────────────────────────────────────

  Widget _devicesTab(List<BiometricDeviceConfig> all, List<List<BiometricDeviceConfig>> dupGroups) {
    final rows = _visibleDevices(all);
    final dupIds = {for (final g in dupGroups) for (final d in g.skip(1)) d.deviceId};
    final selected = rows.where((d) => d.deviceId == _selectedId).firstOrNull;
    final c = context.comfort;
    final branches = BranchDirectory.list();

    final table = OfficeErpCard(
      toolbar: OfficeErpToolbar(
        search: _search,
        searchHint: 'Search name, IP, serial, place',
        onSearch: (v) => setState(() => _query = v.trim()),
        filters: [
          OfficeErpFilter<String>(
            label: 'Branch',
            value: _branchFilter,
            width: 170,
            options: {'': 'All branches', for (final b in branches) b['id']!: b['name']!},
            onChanged: (v) => setState(() => _branchFilter = v),
          ),
          OfficeErpFilter<String>(
            label: 'Show',
            value: _statusFilter,
            options: const {'active': 'In use', 'problem': 'Needs attention', 'retired': 'Retired', 'all': 'All'},
            onChanged: (v) => setState(() => _statusFilter = v),
          ),
        ],
      ),
      child: OfficeErpTable<BiometricDeviceConfig>(
        rows: rows,
        rowKey: (d) => d.deviceId,
        selectedKey: _selectedId,
        onRowTap: (d) {
          setState(() => _selectedId = d.deviceId);
          if (!OfficeErp.wide(context)) {
            OfficeErp.showDetail(context, (ctx) => _devicePanel(d, dupIds.contains(d.deviceId), onClose: () => Navigator.pop(ctx)));
          }
        },
        minWidth: 980,
        empty: Padding(
          padding: const EdgeInsets.all(Gsp.sp6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(GIcons.fingerprint, size: 40, color: c.textMuted),
            const SizedBox(height: Gsp.sp2),
            Text('No devices here yet', style: GText.body1Bold(c.textPrimary)),
            const SizedBox(height: Gsp.sp1),
            Text('Use "Add device" to find a reader on the network and connect it.', style: GText.caption(c.textMuted)),
          ]),
        ),
        columns: [
          OfficeErpColumn(
            label: 'Device',
            flex: 3,
            sortValue: (d) => d.deviceName.toLowerCase(),
            cell: (d) => Row(children: [
              Flexible(child: Text(d.deviceName, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary))),
              if (dupIds.contains(d.deviceId)) ...[
                const SizedBox(width: Gsp.sp1),
                OfficeErpChip('Duplicate', color: c.warning),
              ],
            ]),
          ),
          OfficeErpColumn(
            label: 'Branch · camp',
            flex: 3,
            sortValue: (d) => BiometricDeviceRules.placeLabel(d),
            cell: (d) => Text(BiometricDeviceRules.placeLabel(d), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textSecondary)),
          ),
          OfficeErpColumn(
            label: 'Used for',
            flex: 2,
            sortValue: (d) => d.purpose,
            cell: (d) => Text(BiometricDeviceConfig.purposeLabel(d.purpose), style: GText.body2(c.textSecondary)),
          ),
          OfficeErpColumn(
            label: 'Address',
            flex: 2,
            sortValue: (d) => d.ipAddress,
            cell: (d) => Text('${d.ipAddress}:${d.port}', style: GText.body2(c.textSecondary)),
          ),
          OfficeErpColumn(
            label: 'Serial',
            flex: 2,
            hideBelow: 1100,
            cell: (d) => Text(d.serialNumber.isEmpty ? '—' : d.serialNumber, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textMuted)),
          ),
          OfficeErpColumn(
            label: 'Status',
            width: 120,
            sortValue: (d) => BiometricDeviceRules.statusOf(d),
            cell: (d) {
              final s = BiometricDeviceRules.statusOf(d);
              return Align(alignment: AlignmentDirectional.centerStart, child: OfficeErpChip(s, color: _statusColor(s)));
            },
          ),
          OfficeErpColumn(
            label: 'Last punch',
            flex: 2,
            sortValue: (d) => d.lastPunchAt?.millisecondsSinceEpoch ?? 0,
            cell: (d) => Text(biometricAgo(d.lastPunchAt), style: GText.body2(c.textSecondary)),
          ),
          OfficeErpColumn(
            label: 'Clock',
            width: 90,
            hideBelow: 1200,
            cell: (d) {
              final dr = d.driftSeconds;
              if (dr == null) return Text('—', style: GText.body2(c.textMuted));
              final ok = dr.abs() <= 120;
              return Text(ok ? 'OK' : '${dr > 0 ? '+' : ''}${(dr / 60).round()} min', style: GText.body2(ok ? c.success : c.warning));
            },
          ),
        ],
      ),
    );

    return OfficeErpMasterDetail(
      master: table,
      detail: selected == null ? null : _devicePanel(selected, dupIds.contains(selected.deviceId), onClose: () => setState(() => _selectedId = null)),
    );
  }

  Widget _devicePanel(BiometricDeviceConfig d, bool isDuplicate, {required VoidCallback onClose}) {
    final c = context.comfort;
    final status = BiometricDeviceRules.statusOf(d);
    final keep = isDuplicate ? BiometricDeviceRules.findDuplicate(d, _allDevices) : null;
    return OfficeErpDetailPanel(
      title: d.deviceName,
      subtitle: BiometricDeviceRules.placeLabel(d),
      leading: GModuleTile(icon: GIcons.fingerprint, size: 40, color: _statusColor(status)),
      chips: [
        OfficeErpChip(status, color: _statusColor(status)),
        OfficeErpChip(BiometricDeviceConfig.purposeLabel(d.purpose)),
        if (isDuplicate) OfficeErpChip('Duplicate', color: c.warning),
      ],
      onClose: onClose,
      actions: [
        OutlinedButton.icon(
          onPressed: () => _testDevice(d),
          icon: const Icon(GIcons.network, size: 16),
          label: const Text('Test connection'),
        ),
        if (_canManage && !d.retired)
          OutlinedButton.icon(onPressed: () => _openDeviceDialog(device: d), icon: const Icon(GIcons.edit, size: 16), label: const Text('Edit')),
        if (_canManage && !d.retired)
          OutlinedButton.icon(
            onPressed: () => _retire(d),
            icon: Icon(GIcons.unlist, size: 16, color: c.danger),
            label: Text('Retire', style: TextStyle(color: c.danger)),
          ),
        if (_canManage && d.retired)
          OutlinedButton.icon(onPressed: () => _restore(d), icon: const Icon(GIcons.refresh, size: 16), label: const Text('Bring back')),
      ],
      children: [
        if (isDuplicate && keep != null)
          Padding(
            padding: const EdgeInsets.only(top: Gsp.sp3),
            child: Text(
              'Same device as "${keep.deviceName}". Retire this copy (reason: duplicate) so punches are counted once.',
              style: GText.caption(c.warning),
            ),
          ),
        if (d.lastError.isNotEmpty && !d.retired)
          Padding(
            padding: const EdgeInsets.only(top: Gsp.sp3),
            child: Text('Last problem: ${BiometricProbeResult(ok: false, error: d.lastError).friendlyError}', style: GText.caption(c.danger)),
          ),
        OfficeErpFacts(title: 'Device', facts: [
          ('Address', '${d.ipAddress} : ${d.port}'),
          ('Comm key', d.commKey == 0 ? 'Not set' : 'Set'),
          ('Serial no.', d.serialNumber),
          ('Model', d.model),
          ('Firmware', d.firmware),
        ]),
        OfficeErpFacts(title: 'Place', facts: [
          ('Branch', BiometricDeviceRules.branchName(BiometricDeviceRules.placeOf(d).branchId)),
          ('Camp', BiometricDeviceRules.campName(BiometricDeviceRules.placeOf(d).branchId, BiometricDeviceRules.placeOf(d).campId)),
          ('Used for', BiometricDeviceConfig.purposeLabel(d.purpose)),
        ]),
        OfficeErpFacts(title: 'Activity', facts: [
          ('Last contact', biometricAgo(d.lastHeartbeat)),
          ('Last punch', biometricAgo(d.lastPunchAt)),
          ('Punches handed in', biometricAgo(d.lastSyncTimestamp)),
          ('Clock', d.driftSeconds == null ? '' : (d.driftSeconds!.abs() <= 120 ? 'Correct' : 'Off by ${d.driftSeconds}s (fixed automatically)')),
          ('Clock last fixed', d.clockFixedAt == null ? '' : biometricAgo(d.clockFixedAt)),
        ]),
        if (d.retired)
          OfficeErpFacts(title: 'Retired', facts: [
            ('Reason', d.retiredReason),
            ('When', d.retiredAt == null ? '' : DateFormat('dd-MM-yyyy').format(d.retiredAt!)),
            ('By', d.retiredBy),
          ]),
      ],
    );
  }

  Future<void> _openDeviceDialog({BiometricDeviceConfig? device}) async {
    if (!_canManage) {
      _toast('Only Admin / HQ can add or change devices.', error: true);
      return;
    }
    final saved = await showBiometricDeviceDialog(context, device: device, defaultBranch: _pageBranch);
    if (saved != null) {
      setState(() => _selectedId = saved.deviceId);
      _toast(device == null ? 'Device added. The reader PC picks it up within a minute.' : 'Device saved.');
    }
  }

  Future<void> _testDevice(BiometricDeviceConfig d) async {
    _toast('Testing ${d.deviceName}…');
    final r = await BiometricEngine.instance.probe(d.ipAddress, port: d.port, commKey: d.commKey);
    if (!mounted) return;
    if (r.ok) {
      if (r.serial.isNotEmpty && r.serial != d.serialNumber) {
        await ZkTecoNetworkService.saveDeviceConfig(d.copyWith(serialNumber: r.serial, model: r.model, firmware: r.firmware));
      }
      _toast('Connected: ${r.model.isEmpty ? 'ZKTeco' : r.model} · serial ${r.serial} · ${r.users ?? '?'} people, ${r.records ?? '?'} punches stored.');
    } else {
      _toast(r.friendlyError, error: true);
    }
  }

  Future<void> _retire(BiometricDeviceConfig d) async {
    final reasonCtl = TextEditingController();
    var reason = 'Not used any more';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => GmwfDialog(
          icon: GIcons.fingerprint,
          tone: ctx.comfort.warning,
          title: 'Retire "${d.deviceName}"?',
          onClose: () => Navigator.pop(ctx, false),
          body: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('The device stops being read. Nothing is deleted: its punches stay, and it can be brought back.',
                  style: GText.body2(ctx.comfort.textSecondary)),
              const SizedBox(height: Gsp.sp3),
              GmwfSelect<String>(
                label: 'Reason',
                menuWidth: 300,
                value: reason,
                items: const [
                  GmwfSelectItem('Not used any more', 'Not used any more'),
                  GmwfSelectItem('Duplicate', 'Duplicate (same device added twice)'),
                  GmwfSelectItem('Broken / replaced', 'Broken / replaced'),
                  GmwfSelectItem('Added by mistake', 'Added by mistake'),
                  GmwfSelectItem('Other', 'Other'),
                ],
                onChanged: (v) => setS(() => reason = v),
              ),
              if (reason == 'Other') ...[
                const SizedBox(height: Gsp.sp2),
                TextField(controller: reasonCtl, decoration: const InputDecoration(labelText: 'Write the reason')),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            GmwfPrimaryButton(label: 'Retire', onPressed: () => Navigator.pop(ctx, true)),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final finalReason = reason == 'Other' && reasonCtl.text.trim().isNotEmpty ? reasonCtl.text.trim() : reason;
    await ZkTecoNetworkService.saveDeviceConfig(d.copyWith(
      retired: true,
      enabled: false,
      retiredReason: finalReason,
      retiredAt: DateTime.now(),
      retiredBy: LocalStorageService.getActiveUserRole(),
    ));
    _toast('"${d.deviceName}" retired.');
  }

  Future<void> _restore(BiometricDeviceConfig d) async {
    final dup = BiometricDeviceRules.findDuplicate(d.copyWith(retired: false), _allDevices);
    if (dup != null) {
      _toast('Can\'t bring it back: "${dup.deviceName}" is the same device.', error: true);
      return;
    }
    await ZkTecoNetworkService.saveDeviceConfig(d.copyWith(retired: false, enabled: true, retiredReason: '', mergedInto: ''));
    _toast('"${d.deviceName}" is back in use.');
  }

  // ── PINs tab ────────────────────────────────────────────────────────────

  Widget _pinsTab(List<Map<String, dynamic>> unknown) {
    final credBox = Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox) ? Hive.box(LocalStorageService.biometricCredentialsBox) : null;
    if (credBox == null) return const SizedBox.shrink();
    return ValueListenableBuilder(
      valueListenable: DebouncedBoxListenable.shared(credBox),
      builder: (context, _, _) {
        final rows = _pinRows();
        final q = _pinQuery.toLowerCase();
        final visible = rows.where((r) {
          if (_pinKind != 'all' && r.kind != _pinKind) return false;
          if (_pinState == 'linked' && r.cred == null) return false;
          if (_pinState == 'none' && r.cred != null) return false;
          if (q.isEmpty) return true;
          return r.name.toLowerCase().contains(q) || (r.cred?.biometricPin ?? '').contains(q) || r.detail.toLowerCase().contains(q);
        }).toList();
        final selected = visible.where((r) => r.key == _selectedPinKey).firstOrNull;
        final c = context.comfort;

        // Unknown PINs grouped.
        final byPin = <String, List<Map<String, dynamic>>>{};
        for (final u in unknown) {
          final p = u['pin']?.toString() ?? '';
          if (p.isNotEmpty) (byPin[p] ??= []).add(u);
        }

        final table = OfficeErpCard(
          toolbar: OfficeErpToolbar(
            search: _pinSearch,
            searchHint: 'Search name or PIN',
            onSearch: (v) => setState(() => _pinQuery = v.trim()),
            filters: [
              OfficeErpFilter<String>(
                label: 'People',
                value: _pinKind,
                options: const {'all': 'Everyone', 'employee': 'Staff', 'madrassa_student': 'Madrassa students'},
                onChanged: (v) => setState(() => _pinKind = v),
              ),
              OfficeErpFilter<String>(
                label: 'PIN',
                value: _pinState,
                options: const {'all': 'All', 'linked': 'Has a PIN', 'none': 'No PIN yet'},
                onChanged: (v) => setState(() => _pinState = v),
              ),
            ],
            trailing: [
              if (_canManage)
                OutlinedButton.icon(
                  onPressed: _busy ? null : _autoAssignAll,
                  icon: const Icon(GIcons.add, size: 16),
                  label: const Text('Give PINs to everyone without one'),
                ),
            ],
          ),
          child: OfficeErpTable<_PinRow>(
            rows: visible,
            rowKey: (r) => r.key,
            selectedKey: _selectedPinKey,
            onRowTap: (r) {
              setState(() => _selectedPinKey = r.key);
              if (!OfficeErp.wide(context)) {
                OfficeErp.showDetail(context, (ctx) => _pinPanel(r, onClose: () => Navigator.pop(ctx)));
              }
            },
            columns: [
              OfficeErpColumn(label: 'PIN', width: 80, sortValue: (r) => int.tryParse(r.cred?.biometricPin ?? '') ?? 1 << 30,
                  cell: (r) => Text(r.cred?.biometricPin ?? '—', style: GText.body2Bold(r.cred == null ? c.textMuted : c.textPrimary))),
              OfficeErpColumn(label: 'Name', flex: 3, sortValue: (r) => r.name.toLowerCase(),
                  cell: (r) => Text(r.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textPrimary))),
              OfficeErpColumn(label: 'Who', flex: 2, sortValue: (r) => r.kind,
                  cell: (r) => Text(r.kind == 'madrassa_student' ? 'Madrassa student' : 'Staff', style: GText.body2(c.textSecondary))),
              OfficeErpColumn(label: 'Details', flex: 3, hideBelow: 900,
                  cell: (r) => Text(r.detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textMuted))),
              OfficeErpColumn(label: 'Status', width: 110,
                  cell: (r) => Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: OfficeErpChip(r.cred == null ? 'No PIN' : 'Linked', color: r.cred == null ? c.warning : c.success),
                      )),
            ],
          ),
        );

        final unknownCard = byPin.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.only(bottom: Gsp.sp3),
                child: OfficeErpCard(
                  expand: false,
                  title: 'Unknown PINs (${byPin.length})',
                  subtitle: 'Someone punched with a PIN that is not linked to anyone. Link it and their punches are recorded.',
                  child: Padding(
                    padding: const EdgeInsets.all(Gsp.sp3),
                    child: Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
                      for (final e in (byPin.entries.toList()..sort((a, b) => b.value.length.compareTo(a.value.length))).take(30))
                        ActionChip(
                          avatar: Icon(GIcons.fingerprint, size: 16, color: c.warning),
                          label: Text('PIN ${e.key} · ${e.value.length} punch${e.value.length == 1 ? '' : 'es'}'),
                          onPressed: _canManage ? () => _linkUnknownPin(e.key) : null,
                        ),
                    ]),
                  ),
                ),
              );

        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ?unknownCard,
          Expanded(
            child: OfficeErpMasterDetail(
              master: table,
              detail: selected == null ? null : _pinPanel(selected, onClose: () => setState(() => _selectedPinKey = null)),
            ),
          ),
        ]);
      },
    );
  }

  List<_PinRow> _pinRows() {
    final branch = _pageBranch;
    final creds = ZkTecoNetworkService.getAllCredentials().where((cr) {
      if (branch.isEmpty) return true;
      final b = BranchDirectory.canonical(cr.branchId);
      return b == null || b == branch;
    }).toList();
    final byEntity = {for (final cr in creds) cr.entityId.trim(): cr};
    final rows = <_PinRow>[];
    final seen = <String>{};

    for (final e in FinanceLocalStorage.getEmployees(branch)) {
      final id = (e['localId'] ?? e['id'] ?? '').toString().trim();
      if (id.isEmpty || e['isActive'] == false || FinanceLocalStorage.isEmployeeDeleted(id)) continue;
      final alt = (e['id'] ?? '').toString().trim();
      final cr = byEntity[id] ?? byEntity[alt];
      seen.addAll({id, alt});
      rows.add(_PinRow(
        key: 'e:$id',
        entityId: id,
        name: (e['name'] ?? 'Employee').toString(),
        kind: 'employee',
        branchId: (e['branchId'] ?? branch).toString(),
        detail: [e['role'], e['department']].where((x) => (x ?? '').toString().isNotEmpty).join(' · '),
        cred: cr,
      ));
    }
    for (final s in MadrassaLocalStorage.getAllStudentsCached(branch)) {
      final st = (s['status'] ?? 'active').toString().toLowerCase();
      if (st == 'inactive' || st == 'withdrawn' || st == 'deleted') continue;
      final id = (s['id'] ?? s['localId'] ?? '').toString().trim();
      if (id.isEmpty) continue;
      seen.add(id);
      rows.add(_PinRow(
        key: 'm:$id',
        entityId: id,
        name: (s['name'] ?? s['studentName'] ?? 'Student').toString(),
        kind: 'madrassa_student',
        branchId: (s['branchId'] ?? branch).toString(),
        detail: 'Roll ${s['rollNumber'] ?? s['rollNo'] ?? '—'} · ${s['classId'] ?? s['grade'] ?? ''}',
        cred: byEntity[id],
      ));
    }
    // Linked PINs whose person is not in the lists above (other modules, old records).
    for (final cr in creds) {
      if (seen.contains(cr.entityId.trim())) continue;
      final isStudent = cr.entityType == 'madrassa_student' || cr.entityType == 'student';
      rows.add(_PinRow(
        key: 'c:${cr.entityId}',
        entityId: cr.entityId,
        name: cr.entityName,
        kind: isStudent ? 'madrassa_student' : 'employee',
        branchId: cr.branchId,
        detail: cr.entityType.replaceAll('_', ' '),
        cred: cr,
      ));
    }
    return rows;
  }

  Widget _pinPanel(_PinRow r, {required VoidCallback onClose}) {
    final c = context.comfort;
    final cr = r.cred;
    return OfficeErpDetailPanel(
      title: r.name,
      subtitle: r.kind == 'madrassa_student' ? 'Madrassa student' : 'Staff',
      chips: [OfficeErpChip(cr == null ? 'No PIN' : 'PIN ${cr.biometricPin}', color: cr == null ? c.warning : c.success)],
      onClose: onClose,
      actions: [
        if (_canManage && cr == null)
          FilledButton.icon(onPressed: () => _autoPin(r), icon: const Icon(GIcons.add, size: 16), label: const Text('Give next free PIN')),
        if (_canManage)
          OutlinedButton.icon(onPressed: () => _customPin(r), icon: const Icon(GIcons.edit, size: 16), label: Text(cr == null ? 'Type a PIN' : 'Change PIN')),
        if (_canManage && cr != null)
          OutlinedButton.icon(
            onPressed: () => _unlink(cr),
            icon: Icon(GIcons.cancel, size: 16, color: c.danger),
            label: Text('Unlink', style: TextStyle(color: c.danger)),
          ),
      ],
      children: [
        OfficeErpFacts(title: 'Record', facts: [
          ('ID', r.entityId),
          ('Branch', BiometricDeviceRules.branchName(r.branchId)),
          ('Details', r.detail),
          if (cr != null) ('Linked on', DateFormat('dd-MM-yyyy').format(cr.enrolledAt)),
          if (cr != null && cr.pinHistory.isNotEmpty) ('Old PINs', cr.pinHistory.join(', ')),
        ]),
        if (cr != null) ...[
          const SizedBox(height: Gsp.sp4),
          Text('ADD THE FINGERPRINT ON THE DEVICE', style: GText.overline(c.textMuted)),
          const SizedBox(height: Gsp.sp2),
          Text(
            '1. On the device press M/OK → User Mgt → New User.\n'
            '2. Set User ID to ${cr.biometricPin}.\n'
            '3. Choose Enroll FP and press the finger 3 times.\n'
            'Do this on every device the person uses.',
            style: GText.body2(c.textSecondary),
          ),
        ],
      ],
    );
  }

  Future<void> _autoPin(_PinRow r) async {
    final pin = await ZkTecoNetworkService.assignPinToEntity(entityId: r.entityId, entityName: r.name, entityType: r.kind, branchId: r.branchId);
    await ZkTecoNetworkService.processPendingUnmappedPunches();
    _toast('${r.name} now has PIN $pin.');
  }

  Future<void> _customPin(_PinRow r) async {
    final ctl = TextEditingController(text: r.cred?.biometricPin ?? '');
    final pin = await showDialog<String>(
      context: context,
      builder: (ctx) => GmwfDialog(
        icon: GIcons.fingerprint,
        title: 'PIN for ${r.name}',
        maxWidth: 400,
        body: TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'PIN (the User ID on the device)'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          GmwfPrimaryButton(label: 'Save', onPressed: () => Navigator.pop(ctx, ctl.text.trim())),
        ],
      ),
    );
    if (pin == null || pin.isEmpty) return;
    if (!RegExp(r'^\d{1,9}$').hasMatch(pin)) {
      _toast('A PIN is digits only.', error: true);
      return;
    }
    final owner = ZkTecoNetworkService.getCredentialByPin(pin);
    if (owner != null && owner.entityId != r.entityId) {
      _toast('PIN $pin already belongs to ${owner.entityName}.', error: true);
      return;
    }
    await ZkTecoNetworkService.assignPinToEntity(entityId: r.entityId, entityName: r.name, entityType: r.kind, branchId: r.branchId, customPin: pin);
    final n = await ZkTecoNetworkService.processPendingUnmappedPunches();
    _toast('${r.name} now has PIN $pin.${n > 0 ? ' $n waiting punch(es) recorded.' : ''}');
  }

  Future<void> _unlink(BiometricCredential cr) async {
    final ok = await confirmGmwf(
      context,
      title: 'Unlink PIN ${cr.biometricPin}?',
      message: '${cr.entityName} will have no PIN. Their past attendance stays.',
      confirmLabel: 'Unlink',
    );
    if (ok != true) return;
    await ZkTecoNetworkService.deleteBiometricCredential(cr.entityId, branchId: cr.branchId);
    _toast('PIN ${cr.biometricPin} unlinked.');
  }

  Future<void> _autoAssignAll() async {
    setState(() => _busy = true);
    final n = await ZkTecoNetworkService.bulkAutoAssignBiometricPins(branchId: _pageBranch);
    await ZkTecoNetworkService.processPendingUnmappedPunches();
    if (mounted) setState(() => _busy = false);
    _toast(n == 0 ? 'Everyone already has a PIN.' : 'Gave PINs to $n people.');
  }

  Future<void> _linkUnknownPin(String pin) async {
    final people = _pinRows().where((r) => r.cred == null).toList()..sort((a, b) => a.name.compareTo(b.name));
    _PinRow? chosen;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => GmwfDialog(
          icon: GIcons.fingerprint,
          title: 'Who is PIN $pin?',
          onClose: () => Navigator.pop(ctx, false),
          body: SizedBox(
            width: 440,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Their waiting punches are recorded as soon as you link the PIN.', style: GText.body2(ctx.comfort.textSecondary)),
              const SizedBox(height: Gsp.sp3),
              Autocomplete<_PinRow>(
                displayStringForOption: (r) => '${r.name} (${r.kind == 'madrassa_student' ? 'student' : 'staff'})',
                optionsBuilder: (v) {
                  final q = v.text.toLowerCase();
                  return people.where((r) => q.isEmpty || r.name.toLowerCase().contains(q)).take(50);
                },
                onSelected: (r) => setS(() => chosen = r),
                fieldViewBuilder: (ctx, ctl, focus, submit) => TextField(
                  controller: ctl,
                  focusNode: focus,
                  decoration: const InputDecoration(labelText: 'Search a person without a PIN', prefixIcon: Icon(GIcons.search)),
                ),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            GmwfPrimaryButton(label: 'Link PIN', onPressed: chosen == null ? null : () => Navigator.pop(ctx, true)),
          ],
        ),
      ),
    );
    if (ok != true || chosen == null) return;
    final r = chosen!;
    await ZkTecoNetworkService.assignPinToEntity(entityId: r.entityId, entityName: r.name, entityType: r.kind, branchId: r.branchId, customPin: pin);
    final n = await ZkTecoNetworkService.processPendingUnmappedPunches();
    _toast('PIN $pin linked to ${r.name}. $n punch(es) recorded.');
  }

  // ── Punches tab ─────────────────────────────────────────────────────────

  Widget _punchesTab() {
    final c = context.comfort;
    final rows = [..._punches];
    return OfficeErpCard(
      title: 'Today\'s punches',
      subtitle: 'Newest first. Unknown PINs can be linked from the PINs tab.',
      actions: [
        IconButton(
          tooltip: 'Refresh',
          icon: const Icon(GIcons.refresh),
          onPressed: () => setState(() {
            _punches
              ..clear()
              ..addAll(ZkTecoNetworkService.getRecentPunchesToday());
          }),
        ),
      ],
      child: OfficeErpTable<Map<String, dynamic>>(
        rows: rows,
        rowKey: (p) => '${p['id']}_${p['timestamp']}',
        pageSizes: const [50, 100, 200],
        columns: [
          OfficeErpColumn(
            label: 'Time',
            width: 100,
            sortValue: (p) => p['timestamp']?.toString() ?? '',
            cell: (p) {
              final t = DateTime.tryParse(p['timestamp']?.toString() ?? '');
              return Text(t == null ? '—' : DateFormat('h:mm a').format(t), style: GText.body2(c.textPrimary));
            },
          ),
          OfficeErpColumn(label: 'Person', flex: 3, sortValue: (p) => (p['entityName'] ?? '').toString(),
              cell: (p) => Text((p['entityName'] ?? '').toString(), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textPrimary))),
          OfficeErpColumn(label: 'PIN', width: 80, cell: (p) => Text((p['pin'] ?? '—').toString(), style: GText.body2(c.textSecondary))),
          OfficeErpColumn(label: 'Device', flex: 3, cell: (p) {
            final d = ZkTecoNetworkService.getDeviceByIpOrSn((p['deviceIp'] ?? '').toString(), (p['deviceSn'] ?? '').toString());
            final name = d?.deviceName ?? (p['deviceName'] ?? '').toString();
            return Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textSecondary));
          }),
          OfficeErpColumn(label: 'Status', width: 120, cell: (p) {
            final mapped = p['isMapped'] == true;
            return Align(
              alignment: AlignmentDirectional.centerStart,
              child: OfficeErpChip(mapped ? 'Recorded' : 'Unknown PIN', color: mapped ? c.success : c.warning),
            );
          }),
        ],
      ),
    );
  }
}

class _PinRow {
  _PinRow({
    required this.key,
    required this.entityId,
    required this.name,
    required this.kind,
    required this.branchId,
    required this.detail,
    this.cred,
  });
  final String key;
  final String entityId;
  final String name;
  final String kind;
  final String branchId;
  final String detail;
  final BiometricCredential? cred;
}

// ── Sync tab ──────────────────────────────────────────────────────────────

class _BiometricSyncTab extends StatefulWidget {
  const _BiometricSyncTab({required this.canManage, required this.onToast});
  final bool canManage;
  final void Function(String, {bool error}) onToast;

  @override
  State<_BiometricSyncTab> createState() => _BiometricSyncTabState();
}

class _BiometricSyncTabState extends State<_BiometricSyncTab> {
  BiometricSyncStatus? _s;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await BiometricSync.status();
    if (mounted) setState(() => _s = s);
  }

  Future<void> _run(Future<void> Function() f, String done) async {
    setState(() => _busy = true);
    try {
      await f();
      widget.onToast(done);
    } catch (e) {
      widget.onToast('Failed: $e', error: true);
    }
    if (mounted) setState(() => _busy = false);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final s = _s;
    final e = BiometricEngine.instance;
    final setting = e.readerSetting;
    final report = Hive.isBoxOpen('app_flags') ? Hive.box('app_flags').get('${BiometricSync.repairFlag}_report') : null;
    return SingleChildScrollView(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        OfficeErpCard(
          expand: false,
          title: 'Waiting to be sent',
          subtitle: 'Everything is sent automatically every 30 minutes. Use the buttons to do it now.',
          actions: [
            if (_busy) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: Gsp.sp2),
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _run(() => BiometricSync.uploadPending(manual: true), 'Upload started.'),
              icon: const Icon(GIcons.upload, size: 16),
              label: const Text('Upload now'),
            ),
            const SizedBox(width: Gsp.sp2),
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _run(() => BiometricSync.downloadRecent(force: true), 'This month and last month downloaded.'),
              icon: const Icon(GIcons.download, size: 16),
              label: const Text('Download now'),
            ),
          ],
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gsp.sp4, 0, Gsp.sp4, Gsp.sp4),
            child: s == null
                ? const Padding(padding: EdgeInsets.all(Gsp.sp4), child: LinearProgressIndicator())
                : OfficeErpFacts(title: 'On this PC', facts: [
                    ('Attendance days not uploaded', '${s.attendancePending}'),
                    ('Unknown-PIN punches', '${s.unmappedWaiting} (${s.unmappedNotUploaded} not uploaded)'),
                    ('Punch files from the reader', s.outboxFiles == 0 ? 'None waiting' : '${s.outboxFiles} waiting'),
                    ('Last upload pass', biometricAgo(s.lastUpload)),
                    ('Last download', biometricAgo(s.lastDownload)),
                  ]),
          ),
        ),
        const SizedBox(height: Gsp.sp3),
        OfficeErpCard(
          expand: false,
          title: 'Which PC reads the devices',
          subtitle: 'One PC per branch reads the devices. Normally the branch server PC.',
          child: Padding(
            padding: const EdgeInsets.all(Gsp.sp3),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              RadioGroup<String>(
                groupValue: setting == null ? 'auto' : (setting ? 'yes' : 'no'),
                onChanged: (v) async {
                  if (!widget.canManage || v == null) return;
                  await e.setReaderSetting(v == 'auto' ? null : v == 'yes');
                  if (mounted) setState(() {});
                },
                child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  RadioListTile<String>(value: 'auto', title: Text('Automatic (the branch server PC reads)'), dense: true),
                  RadioListTile<String>(value: 'yes', title: Text('This PC reads the devices'), dense: true),
                  RadioListTile<String>(value: 'no', title: Text('This PC never reads devices'), dense: true),
                ]),
              ),
              const SizedBox(height: Gsp.sp2),
              Text(
                'Now: ${e.isReaderPc ? 'this PC reads ${BiometricDeviceRules.branchName(e.readerBranch)} devices' : 'this PC does not read devices'}.'
                '${widget.canManage ? '' : ' Only Admin / HQ can change this.'}',
                style: GText.caption(c.textMuted),
              ),
            ]),
          ),
        ),
        const SizedBox(height: Gsp.sp3),
        OfficeErpCard(
          expand: false,
          title: 'One-time clean-up',
          subtitle: 'Runs once on each PC: tidies branch / camp, merges duplicate devices (retired, not deleted) and re-sends attendance with no upload proof.',
          actions: [
            if (widget.canManage)
              OutlinedButton(
                onPressed: _busy ? null : () => _run(() => BiometricSync.repairOnce(force: true), 'Clean-up done.'),
                child: const Text('Run again'),
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Gsp.sp4, 0, Gsp.sp4, Gsp.sp4),
            child: OfficeErpFacts(title: 'Last result', facts: [
              ('Devices tidied', '${report is Map ? report['normalized'] ?? 0 : '—'}'),
              ('Duplicates merged', '${report is Map ? report['merged'] ?? 0 : '—'}'),
              ('Attendance days re-sent', '${report is Map ? report['attendanceRequeued'] ?? 0 : '—'}'),
            ]),
          ),
        ),
      ]),
    );
  }
}
