// lib/widgets/server_screen/server_settings_view.dart
//
// Server screen › Settings (redesign 2026-12-09). ONE page, no tabs and no dialogs
// (user, 2026-12-09), top to bottom:
//   Look             the signed-in user's own theme, dark mode, text size and medicine icons
//                    (the same per-user settings as the Appearance window elsewhere)
//   Server location  the branch is locked to the signed-in account (§4zz-q); only the camp
//                    can change, through the existing location dialog
//   Stock wipe       folded away; opens the inventory wipe (password, pool, confirm)
// Colours come only from the user's theme.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../pages/dispensary/widgets/medicine_icon_badge.dart' show MedicineTypeIcon;
import '../../services/stock/stock_authority.dart';
import '../../services/stock/stock_pool.dart';
import '../../services/stock/stock_wipe_service.dart';
import '../../services/user_theme_service.dart';
import '../erp/office_erp.dart';
import '../gmwf_dialog.dart';
import '../gmwf_select.dart';

class ServerSettingsView extends StatefulWidget {
  const ServerSettingsView({
    super.key,
    required this.branchId,
    required this.branchLabel,
    required this.locationSource,
    required this.onChangeLocation,
    this.locationWarning,
  });

  final String branchId;
  final String branchLabel;

  /// How the location was decided, in plain words.
  final String locationSource;
  final String? locationWarning;
  final VoidCallback onChangeLocation;

  @override
  State<ServerSettingsView> createState() => _ServerSettingsViewState();
}

class _ServerSettingsViewState extends State<ServerSettingsView> {
  bool _wipeOpen = false;

  static const _blurbs = {
    GThemeChoice.gmwf: 'Emerald and gold. The default.',
    GThemeChoice.nexus: 'Graphite and cobalt blue.',
    GThemeChoice.twilight: 'Plum and violet.',
  };

  static const _textSizes = [(0.85, 'Small'), (1.0, 'Normal'), (1.15, 'Large'), (1.30, 'Larger')];

  Box? get _settings => Hive.isBoxOpen('app_settings') ? Hive.box('app_settings') : null;

  Future<void> _put(String key, Object value) async {
    final box = _settings;
    if (box == null) return;
    await box.put(key, value);
    UserThemeService.notifyThemeChanged();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return OfficeErpPage(
      title: 'Settings',
      icon: GIcons.settings,
      scroll: true,
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _look(context),
            const SizedBox(height: Gsp.sp4),
            _location(context),
            const SizedBox(height: Gsp.sp4),
            _wipe(context),
          ]),
        ),
      ),
    );
  }

  // ── Look ──────────────────────────────────────────────────────────────────

  Widget _look(BuildContext context) {
    final c = context.comfort;
    final dark = UserThemeService.isDarkMode();
    final current = UserThemeService.getThemeChoice();
    final scale = ((_settings?.get('font_scale', defaultValue: 1.0) as num?) ?? 1.0).toDouble();
    final classic = _settings?.get(MedicineTypeIcon.styleKey, defaultValue: 'new') == 'classic';

    Widget row(IconData icon, String title, String hint, Widget control) => Padding(
          padding: const EdgeInsets.symmetric(vertical: Gsp.sp3),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Gsp.sp4,
            runSpacing: Gsp.sp2,
            children: [
              SizedBox(
                width: 260,
                child: Row(children: [
                  Icon(icon, size: 20, color: c.textSecondary),
                  const SizedBox(width: Gsp.sp3),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, style: GText.body2Bold(c.textPrimary)),
                      Text(hint, style: GText.caption(c.textMuted)),
                    ]),
                  ),
                ]),
              ),
              control,
            ],
          ),
        );

    return OfficeErpCard(
      title: 'Look',
      subtitle: 'Your own choice. It follows you to every PC you sign in on.',
      expand: false,
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp4, Gsp.sp4, Gsp.sp2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: Gsp.sp3, runSpacing: Gsp.sp3, children: [
          for (final choice in GThemeChoice.values)
            _ThemeChoiceCard(
              choice: choice,
              blurb: _blurbs[choice] ?? '',
              selected: choice == current,
              dark: dark,
              onTap: () async {
                await UserThemeService.setThemeChoice(choice);
                if (mounted) setState(() {});
              },
            ),
        ]),
        const SizedBox(height: Gsp.sp2),
        Divider(color: c.border),
        row(
          dark ? GIcons.darkMode : GIcons.lightMode,
          'Dark mode',
          'Easier on the eyes at night',
          Switch(
            value: dark,
            onChanged: (v) async {
              await UserThemeService.setDarkMode(v);
              if (mounted) setState(() {});
            },
          ),
        ),
        Divider(height: 1, color: c.border),
        row(
          GIcons.visibility,
          'Text size',
          'Bigger text on every screen',
          SegmentedButton<double>(
            showSelectedIcon: false,
            segments: [for (final (v, label) in _textSizes) ButtonSegment(value: v, label: Text(label))],
            selected: {for (final (v, _) in _textSizes) if ((scale - v).abs() < 0.05) v},
            emptySelectionAllowed: true,
            onSelectionChanged: (s) {
              if (s.isNotEmpty) _put('font_scale', s.first);
            },
          ),
        ),
        Divider(height: 1, color: c.border),
        row(
          GIcons.inventory,
          'Medicine icons',
          'How medicine forms are drawn in lists',
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('New (drawn)')),
              ButtonSegment(value: true, label: Text('Classic')),
            ],
            selected: {classic},
            onSelectionChanged: (s) => _put(MedicineTypeIcon.styleKey, s.first ? 'classic' : 'new'),
          ),
        ),
      ]),
    );
  }

  // ── Server location ───────────────────────────────────────────────────────

  Widget _location(BuildContext context) {
    final c = context.comfort;
    return OfficeErpCard(
      title: 'Where this server works',
      subtitle: 'Desks of this branch connect to it; desks of another branch are refused.',
      expand: false,
      actions: [
        OutlinedButton.icon(onPressed: widget.onChangeLocation, icon: const Icon(GIcons.edit, size: 16), label: const Text('Change camp')),
      ],
      padding: const EdgeInsets.all(Gsp.sp4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (widget.locationWarning != null) ...[
          Container(
            padding: const EdgeInsets.all(Gsp.sp3),
            decoration: BoxDecoration(color: c.warningBg, borderRadius: OfficeErp.radius, border: Border.all(color: c.warning.withValues(alpha: 0.5))),
            child: Row(children: [
              Icon(GIcons.warning, color: c.warning, size: 20),
              const SizedBox(width: Gsp.sp3),
              Expanded(child: Text(widget.locationWarning!, style: GText.body2Bold(c.textPrimary))),
            ]),
          ),
          const SizedBox(height: Gsp.sp3),
        ],
        Row(children: [
          GModuleTile(icon: GIcons.location, size: 40),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(widget.branchLabel, style: GText.h3(c.textPrimary)),
              const SizedBox(height: 2),
              Text('Set by: ${widget.locationSource}', style: GText.caption(c.textMuted)),
            ]),
          ),
        ]),
      ]),
    );
  }

  // ── Stock wipe (folded away) ──────────────────────────────────────────────

  Widget _wipe(BuildContext context) {
    final c = context.comfort;
    return OfficeErpCard(
      title: 'Stock wipe',
      subtitle: 'Only when told to by HQ. Removes a whole stock pool for good.',
      expand: false,
      actions: [
        if (_wipeOpen)
          TextButton(onPressed: () => setState(() => _wipeOpen = false), child: const Text('Close'))
        else
          OutlinedButton.icon(
            onPressed: () => setState(() => _wipeOpen = true),
            icon: Icon(GIcons.delete, size: 16, color: c.danger),
            label: Text('Wipe a stock pool…', style: TextStyle(color: c.danger)),
          ),
      ],
      padding: _wipeOpen ? const EdgeInsets.all(Gsp.sp4) : EdgeInsets.zero,
      child: _wipeOpen ? ServerStockWipePanel(branchId: widget.branchId) : const SizedBox.shrink(),
    );
  }
}

class _ThemeChoiceCard extends StatelessWidget {
  const _ThemeChoiceCard({required this.choice, required this.blurb, required this.selected, required this.dark, required this.onTap});
  final GThemeChoice choice;
  final String blurb;
  final bool selected;
  final bool dark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    // Swatches of that theme, read from gmwf_ui (no fixed colours here).
    final t = GTheme.colors(dark ? Brightness.dark : Brightness.light, family: choice.family);
    return SizedBox(
      width: 230,
      child: Material(
        color: selected ? c.brandSoft : c.surface,
        shape: RoundedRectangleBorder(borderRadius: Gr.input, side: BorderSide(color: selected ? c.brand : c.border, width: selected ? 1.5 : 1)),
        child: InkWell(
          borderRadius: Gr.input,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(Gsp.sp3),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              // A tiny picture of the theme: sidebar strip, page, a brand button.
              ClipRRect(
                borderRadius: Gr.badge,
                child: SizedBox(
                  height: 44,
                  child: Row(children: [
                    Container(width: 34, color: t.sidebarBg),
                    Expanded(
                      child: Container(
                        color: t.background,
                        padding: const EdgeInsets.all(6),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(child: Container(decoration: BoxDecoration(color: t.surface, borderRadius: BorderRadius.circular(3)))),
                          const SizedBox(width: 6),
                          Container(width: 22, height: 10, decoration: BoxDecoration(color: t.brand, borderRadius: BorderRadius.circular(3))),
                        ]),
                      ),
                    ),
                  ]),
                ),
              ),
              const SizedBox(height: Gsp.sp2),
              Row(children: [
                Expanded(child: Text(choice.label, style: GText.body2Bold(c.textPrimary))),
                if (selected) Icon(GIcons.checkCircle, size: 18, color: c.brand),
              ]),
              Text(blurb, style: GText.caption(c.textMuted)),
            ]),
          ),
        ),
      ),
    );
  }
}

// ── Stock wipe ──────────────────────────────────────────────────────────────

/// Wipes one stock pool (local, cloud, and a wipe signal to the desks). Needs the wipe
/// password each time. Same StockAuthority / StockWipeService calls as before 2026-12-09.
class ServerStockWipePanel extends StatefulWidget {
  const ServerStockWipePanel({super.key, required this.branchId});
  final String branchId;

  @override
  State<ServerStockWipePanel> createState() => _ServerStockWipePanelState();
}

class _ServerStockWipePanelState extends State<ServerStockWipePanel> {
  StockPool? _selectedPool;
  List<StockPool> _pools = [];

  final _pwCtrl = TextEditingController();
  bool _obscure = true;
  bool _pwVerified = false;
  String? _pwError;

  bool _wiping = false;
  final List<String> _log = [];
  WipeResult? _result;

  @override
  void initState() {
    super.initState();
    _loadPools();
  }

  @override
  void didUpdateWidget(covariant ServerStockWipePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) _loadPools();
  }

  void _loadPools() {
    final pools = StockPool.allFor(widget.branchId);
    setState(() {
      _pools = pools;
      _selectedPool = pools.isNotEmpty ? pools.first : null;
    });
  }

  @override
  void dispose() {
    _pwCtrl.dispose();
    super.dispose();
  }

  void _submitPassword() {
    final pw = _pwCtrl.text.trim();
    if (pw.isEmpty) {
      setState(() => _pwError = 'Please enter the password.');
      return;
    }
    if (!StockAuthority.verifyWipePassword(pw)) {
      setState(() => _pwError = 'Incorrect password.');
      return;
    }
    setState(() {
      _pwVerified = true;
      _pwError = null;
    });
  }

  Future<void> _doWipe() async {
    final pool = _selectedPool;
    if (pool == null || _wiping) return;

    final confirmed = await confirmGmwf(
      context,
      title: 'Wipe stock pool "${pool.key}"?',
      message: 'This removes every medicine and stock movement of this pool:\n\n'
          '• on this server\n'
          '• in the cloud (${pool.cloudBranch}/${pool.collection})\n'
          '• on every connected Doctor, Reception, Dispensary and Hybrid desk\n\n'
          'It cannot be undone.',
      confirmLabel: 'Wipe now',
      danger: true,
    );
    if (!confirmed || !mounted) return;

    setState(() {
      _wiping = true;
      _log.clear();
      _result = null;
    });

    final result = await StockWipeService.wipePool(pool, onProgress: (msg) {
      if (mounted) setState(() => _log.add(msg));
    });

    if (mounted) {
      setState(() {
        _wiping = false;
        _result = result;
        // Each wipe needs the password again.
        _pwVerified = false;
        _pwCtrl.clear();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final r = _result;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Container(
        padding: const EdgeInsets.all(Gsp.sp3),
        decoration: BoxDecoration(color: c.dangerBg, borderRadius: OfficeErp.radius, border: Border.all(color: c.danger.withValues(alpha: 0.4))),
        child: Row(children: [
          Icon(GIcons.warning, color: c.danger, size: 22),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Removes stock for good', style: GText.body2Bold(c.danger)),
              Text('Wipes all medicines and stock movements of one pool on this server, the desks and the cloud. The wipe password is asked every time.',
                  style: GText.caption(c.textSecondary)),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: Gsp.sp4),
      OfficeErpCard(
        title: '1. Pick the stock pool',
        expand: false,
        padding: const EdgeInsets.all(Gsp.sp4),
        child: _pools.isEmpty
            ? Text('No stock pool found for this branch.', style: GText.body2(c.textSecondary))
            : GmwfSelect<String>(
                label: 'Stock pool',
                value: _selectedPool?.key ?? _pools.first.key,
                expand: true,
                items: [for (final p in _pools) GmwfSelectItem(p.key, p.key, subtitle: 'Cloud: ${p.cloudBranch}/${p.collection}')],
                onChanged: (v) {
                  if (_wiping) return;
                  setState(() => _selectedPool = _pools.firstWhere((p) => p.key == v, orElse: () => _pools.first));
                },
              ),
      ),
      const SizedBox(height: Gsp.sp3),
      if (!_pwVerified)
        OfficeErpCard(
          title: '2. Wipe password',
          subtitle: 'Unlocks the wipe button',
          expand: false,
          padding: const EdgeInsets.all(Gsp.sp4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextFormField(
              controller: _pwCtrl,
              obscureText: _obscure,
              onChanged: (_) {
                if (_pwError != null) setState(() => _pwError = null);
              },
              onFieldSubmitted: (_) => _submitPassword(),
              decoration: InputDecoration(
                labelText: 'Password',
                errorText: _pwError,
                suffixIcon: IconButton(
                  tooltip: _obscure ? 'Show password' : 'Hide password',
                  icon: Icon(_obscure ? GIcons.visibilityOff : GIcons.visibility, size: 18),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
            const SizedBox(height: Gsp.sp3),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.icon(onPressed: _submitPassword, icon: const Icon(GIcons.lock, size: 16), label: const Text('Check password')),
            ),
          ]),
        )
      else
        OfficeErpCard(
          title: '2. Wipe',
          expand: false,
          padding: const EdgeInsets.all(Gsp.sp4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(GIcons.checkCircle, color: c.success, size: 16),
              const SizedBox(width: Gsp.sp2),
              Expanded(child: Text('Password correct. Pool: ${_selectedPool?.key ?? '—'}', style: GText.body2(c.success))),
            ]),
            if (_wiping) ...[
              const SizedBox(height: Gsp.sp3),
              LinearProgressIndicator(minHeight: 4, color: c.danger, backgroundColor: c.surfaceSunken),
              const SizedBox(height: Gsp.sp1),
              Text('Wiping: this PC, upload queue, cloud, then the desks…', style: GText.caption(c.textMuted)),
            ],
            const SizedBox(height: Gsp.sp3),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: GmwfPrimaryButton(
                label: 'Wipe this stock pool',
                icon: GIcons.delete,
                danger: true,
                busy: _wiping,
                busyLabel: 'Wiping…',
                onPressed: (_wiping || _selectedPool == null) ? null : _doWipe,
              ),
            ),
          ]),
        ),
      if (_log.isNotEmpty || r != null) ...[
        const SizedBox(height: Gsp.sp3),
        OfficeErpCard(
          title: 'What happened',
          expand: false,
          actions: [
            if (_wiping)
              OfficeErpChip('Running', color: c.warning)
            else if (r != null)
              OfficeErpChip(r.hasErrors ? 'Finished with notes' : 'Finished', color: r.hasErrors ? c.warning : c.success),
          ],
          padding: const EdgeInsets.all(Gsp.sp4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              padding: const EdgeInsets.all(Gsp.sp3),
              decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: Gr.input, border: Border.all(color: c.border)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final l in _log)
                  Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('▸  $l', style: GFonts.mono(size: 12, color: c.textPrimary))),
              ]),
            ),
            if (r != null)
              OfficeErpFacts(title: 'Result', facts: [
                ('Medicines wiped here', '${r.itemsWiped}'),
                ('Movements cleared', '${r.movesWiped}'),
                ('Cloud records removed', '${r.cloudDocsDeleted}'),
                if (r.hasErrors) ('Notes', r.errors.join('\n')),
              ]),
          ]),
        ),
      ],
    ]);
  }
}
