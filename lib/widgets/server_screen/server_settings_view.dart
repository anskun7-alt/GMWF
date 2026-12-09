// lib/widgets/server_screen/server_settings_view.dart
//
// Server screen › Settings (redesign 2026-12-09). Three tabs, picked in the top bar:
//   Appearance       the signed-in user's own theme + dark mode (the same per-user setting
//                    as Settings › Appearance; the old separate server theme is gone)
//   Server location  the branch is locked to the signed-in account (§4zz-q); only the camp
//                    can change, through the existing location dialog
//   Stock wipe       the inventory wipe (password, pool, confirm), same service calls
// Colours come only from the user's theme.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../services/stock/stock_authority.dart';
import '../../services/stock/stock_pool.dart';
import '../../services/stock/stock_wipe_service.dart';
import '../../services/user_theme_service.dart';
import '../appearance_dialog.dart';
import '../erp/office_erp.dart';
import '../gmwf_dialog.dart';
import '../gmwf_select.dart';

class ServerSettingsView extends StatelessWidget {
  const ServerSettingsView({
    super.key,
    required this.tab,
    required this.branchId,
    required this.branchLabel,
    required this.locationSource,
    required this.onChangeLocation,
    this.locationWarning,
  });

  /// 0 Appearance · 1 Server location · 2 Stock wipe.
  final int tab;
  final String branchId;
  final String branchLabel;

  /// How the location was decided, in plain words.
  final String locationSource;
  final String? locationWarning;
  final VoidCallback onChangeLocation;

  static const tabLabels = ['Appearance', 'Server location', 'Stock wipe'];
  static const tabIcons = [GIcons.palette, GIcons.location, GIcons.inventory];

  @override
  Widget build(BuildContext context) {
    return OfficeErpPage(
      title: tabLabels[tab.clamp(0, 2)],
      icon: tabIcons[tab.clamp(0, 2)],
      scroll: true,
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: switch (tab) {
            1 => _LocationPanel(
                branchLabel: branchLabel,
                source: locationSource,
                warning: locationWarning,
                onChange: onChangeLocation,
              ),
            2 => ServerStockWipePanel(branchId: branchId),
            _ => const _AppearancePanel(),
          },
        ),
      ),
    );
  }
}

// ── Appearance ──────────────────────────────────────────────────────────────

class _AppearancePanel extends StatelessWidget {
  const _AppearancePanel();

  static const _blurbs = {
    GThemeChoice.gmwf: 'Emerald and gold. The default.',
    GThemeChoice.nexus: 'Graphite and cobalt blue.',
    GThemeChoice.twilight: 'Plum and violet.',
  };

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final dark = UserThemeService.isDarkMode();
    final current = UserThemeService.getThemeChoice();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      OfficeErpCard(
        title: 'Theme',
        subtitle: 'Your own choice: the same one you see in Settings › Appearance on any PC.',
        expand: false,
        padding: const EdgeInsets.all(Gsp.sp4),
        child: Wrap(spacing: Gsp.sp3, runSpacing: Gsp.sp3, children: [
          for (final choice in GThemeChoice.values)
            _ThemeChoiceCard(
              choice: choice,
              blurb: _blurbs[choice] ?? '',
              selected: choice == current,
              dark: dark,
              onTap: () => UserThemeService.setThemeChoice(choice),
            ),
        ]),
      ),
      const SizedBox(height: Gsp.sp4),
      OfficeErpCard(
        expand: false,
        child: Column(children: [
          SwitchListTile(
            value: dark,
            onChanged: (v) => UserThemeService.setDarkMode(v),
            secondary: Icon(dark ? GIcons.darkMode : GIcons.lightMode, color: c.textSecondary),
            title: Text('Dark mode', style: GText.body2Bold(c.textPrimary)),
            subtitle: Text(dark ? 'On' : 'Off', style: GText.caption(c.textMuted)),
          ),
          Divider(height: 1, color: c.border),
          ListTile(
            leading: Icon(GIcons.settings, color: c.textSecondary),
            title: Text('Text size and medicine icons', style: GText.body2Bold(c.textPrimary)),
            subtitle: Text('Opens the full appearance window', style: GText.caption(c.textMuted)),
            trailing: OutlinedButton(onPressed: () => AppearanceDialog.show(context), child: const Text('Open')),
          ),
        ]),
      ),
    ]);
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
      width: 220,
      child: Material(
        color: selected ? c.brandSoft : c.surface,
        shape: RoundedRectangleBorder(borderRadius: Gr.input, side: BorderSide(color: selected ? c.brand : c.border, width: selected ? 1.5 : 1)),
        child: InkWell(
          borderRadius: Gr.input,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(Gsp.sp3),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                for (final sw in [t.sidebarBg, t.brand, t.background])
                  Container(
                    width: 22,
                    height: 22,
                    margin: const EdgeInsetsDirectional.only(end: Gsp.sp1),
                    decoration: BoxDecoration(color: sw, shape: BoxShape.circle, border: Border.all(color: c.border)),
                  ),
                const Spacer(),
                if (selected) Icon(GIcons.checkCircle, size: 18, color: c.brand),
              ]),
              const SizedBox(height: Gsp.sp2),
              Text(choice.label, style: GText.body2Bold(c.textPrimary)),
              Text(blurb, style: GText.caption(c.textMuted)),
            ]),
          ),
        ),
      ),
    );
  }
}

// ── Server location ─────────────────────────────────────────────────────────

class _LocationPanel extends StatelessWidget {
  const _LocationPanel({required this.branchLabel, required this.source, required this.warning, required this.onChange});
  final String branchLabel;
  final String source;
  final String? warning;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (warning != null) ...[
        Container(
          padding: const EdgeInsets.all(Gsp.sp3),
          decoration: BoxDecoration(color: c.warningBg, borderRadius: OfficeErp.radius, border: Border.all(color: c.warning.withValues(alpha: 0.4))),
          child: Row(children: [
            Icon(GIcons.warning, color: c.warning, size: 20),
            const SizedBox(width: Gsp.sp3),
            Expanded(child: Text(warning!, style: GText.body2Bold(c.textPrimary))),
          ]),
        ),
        const SizedBox(height: Gsp.sp3),
      ],
      OfficeErpCard(
        title: 'Where this server works',
        subtitle: 'Desks of this branch connect to it; desks of another branch are refused.',
        expand: false,
        actions: [
          FilledButton.icon(onPressed: onChange, icon: const Icon(GIcons.edit, size: 16), label: const Text('Change camp')),
        ],
        padding: const EdgeInsets.fromLTRB(Gsp.sp4, 0, Gsp.sp4, Gsp.sp4),
        child: OfficeErpFacts(title: 'Location', facts: [
          ('Branch and camp', branchLabel),
          ('Decided by', source),
        ]),
      ),
    ]);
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
