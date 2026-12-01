// Server dashboard › System › Settings. Users & sessions, resources and network moved
// to server_erp_views.dart (Office ERP kit, 2026-12-01).

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../services/stock/stock_authority.dart';
import '../../services/stock/stock_pool.dart';
import '../../services/stock/stock_wipe_service.dart';
import '../erp/office_erp.dart';
import 'nexus_colors.dart';
import 'server_theme_selector.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Settings view (Tab 11). Multi-server mesh, biometric devices, Python engine and
// the data vault have their own sidebar tabs, so they are not repeated here.
// ─────────────────────────────────────────────────────────────────────────────
class NexusSettingsView extends StatefulWidget {
  final String branchId;

  const NexusSettingsView({super.key, required this.branchId});

  @override
  State<NexusSettingsView> createState() => _NexusSettingsViewState();
}

class _NexusSettingsViewState extends State<NexusSettingsView> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return OfficeErpPage(
      title: 'Settings',
      subtitle: 'Server look and stock tools',
      icon: GIcons.settings,
      breadcrumbs: const ['Server', 'System'],
      scroll: true,
      tabs: OfficeErpTabs(
        labels: const ['Appearance', 'Inventory wipe'],
        icons: const [GIcons.palette, GIcons.inventory],
        selected: _tab,
        onChanged: (i) => setState(() => _tab = i),
      ),
      child: _tab == 0
          ? OfficeErpCard(
              expand: false,
              title: 'Server dashboard theme',
              subtitle: 'Midnight Plum or Nexus Core, light/hybrid or dark.',
              actions: const [ServerThemeSelectorButton()],
              padding: const EdgeInsets.all(Gsp.sp4),
              child: Text(
                'Every page of the server dashboard (sidebar, top bar and all tabs) uses the theme picked here.',
                style: GText.body2(c.textSecondary),
              ),
            )
          : _NexusInventoryWipePanel(branchId: widget.branchId),
    );
  }
}
// ─────────────────────────────────────────────────────────────────────────────
// Inventory Wipe Panel (5th sub-tab in NexusSettingsView)
// ─────────────────────────────────────────────────────────────────────────────
class _NexusInventoryWipePanel extends StatefulWidget {
  final String branchId;
  const _NexusInventoryWipePanel({required this.branchId});

  @override
  State<_NexusInventoryWipePanel> createState() => _NexusInventoryWipePanelState();
}

class _NexusInventoryWipePanelState extends State<_NexusInventoryWipePanel> {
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
  void didUpdateWidget(covariant _NexusInventoryWipePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) {
      _loadPools();
    }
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

    final confirmed = await showDialog<bool>(
      context: context,
      // Server dashboard has its own theme (NexusColors), so the dialog uses it.
      builder: (_) => AlertDialog(
        backgroundColor: NexusColors.cardBg,
        surfaceTintColor: Colors.transparent,
        title: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: NexusColors.error.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.warning_amber_rounded, size: 18, color: NexusColors.error),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Final Confirmation',
                style: GoogleFonts.inter(fontSize: 17, fontWeight: FontWeight.w700, color: NexusColors.textMain),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Text(
              'You are about to permanently wipe ALL inventory details for pool "${pool.key}".\n\n'
              'This will:\n'
              '• Delete all items & movements from local storage (Server)\n'
              '• Delete all inventory documents in Firestore cloud (${pool.cloudBranch}/${pool.collection})\n'
              '• Broadcast an instant wipe signal to all connected Doctor, Receptionist, Dispensary, and Hybrid desks\n\n'
              'This action CANNOT be undone. Are you absolutely sure?',
              style: GoogleFonts.inter(fontSize: 13, color: NexusColors.textSecondary),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('Cancel', style: GoogleFonts.inter(color: NexusColors.textSecondary)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: NexusColors.error,
              foregroundColor: NexusColors.onPrimary,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text('Wipe now', style: GoogleFonts.inter(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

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
    final cardDeco = BoxDecoration(
      color: NexusColors.cardBg,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: NexusColors.cardBorder),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Danger Notice
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.red.shade900.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.red.shade700.withValues(alpha: 0.5)),
          ),
          child: Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.red.shade400, size: 24),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'PERMANENT INVENTORY WIPE',
                      style: GoogleFonts.inter(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                        color: Colors.red.shade400,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Wipes all medicines and stock movements from local databases (Server & connected Doctor/Dispensary/Hybrid desks) '
                      'and Firestore cloud. Password verification is required before initiating.',
                      style: GoogleFonts.inter(fontSize: 11.5, color: NexusColors.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Step 1: Select Pool
        Container(
          padding: const EdgeInsets.all(16),
          decoration: cardDeco,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Step 1 — Select Branch / Camp Inventory Pool',
                  style: GoogleFonts.inter(fontSize: 13.5, fontWeight: FontWeight.w700, color: NexusColors.textMain)),
              const SizedBox(height: 10),
              if (_pools.isEmpty)
                Text('No pools found for branch "${widget.branchId}".',
                    style: GoogleFonts.inter(fontSize: 12, color: NexusColors.textSecondary))
              else
                DropdownButtonFormField<StockPool>(
                  initialValue: _selectedPool,
                  dropdownColor: NexusColors.cardBg,
                  style: GoogleFonts.inter(fontSize: 13, color: NexusColors.textMain),
                  decoration: InputDecoration(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: NexusColors.cardBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: NexusColors.cardBorder),
                    ),
                  ),
                  items: _pools.map((p) => DropdownMenuItem(
                    value: p,
                    child: Text('${p.key}  (Cloud: ${p.cloudBranch}/${p.collection})',
                        style: GoogleFonts.inter(fontSize: 12.5)),
                  )).toList(),
                  onChanged: _wiping ? null : (v) => setState(() => _selectedPool = v),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Step 2: Password
        if (!_pwVerified)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: cardDeco,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Step 2 — Password Verification',
                    style: GoogleFonts.inter(fontSize: 13.5, fontWeight: FontWeight.w700, color: NexusColors.textMain)),
                const SizedBox(height: 4),
                Text('Enter the wipe password to unlock the wipe action.',
                    style: GoogleFonts.inter(fontSize: 11.5, color: NexusColors.textSecondary)),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _pwCtrl,
                  obscureText: _obscure,
                  style: GoogleFonts.inter(fontSize: 13, color: NexusColors.textMain),
                  onChanged: (_) {
                    if (_pwError != null) setState(() => _pwError = null);
                  },
                  onFieldSubmitted: (_) => _submitPassword(),
                  decoration: InputDecoration(
                    labelText: 'Password',
                    labelStyle: GoogleFonts.inter(fontSize: 12, color: NexusColors.textSecondary),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: NexusColors.cardBorder)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: NexusColors.cardBorder)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: NexusColors.primary)),
                    suffixIcon: IconButton(
                      icon: Icon(_obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined, size: 18, color: NexusColors.textSecondary),
                      onPressed: () => setState(() => _obscure = !_obscure),
                    ),
                  ),
                ),
                if (_pwError != null) ...[
                  const SizedBox(height: 6),
                  Text(_pwError!, style: GoogleFonts.inter(fontSize: 11.5, color: Colors.red.shade400)),
                ],
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: NexusColors.primary,
                      foregroundColor: NexusColors.onPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    icon: const Icon(Icons.lock_open_rounded, size: 18),
                    label: Text('Verify & Unlock Wipe', style: GoogleFonts.inter(fontWeight: FontWeight.w600, fontSize: 13)),
                    onPressed: _submitPassword,
                  ),
                ),
              ],
            ),
          ),

        // Step 2 (Unlocked): Wipe Button
        if (_pwVerified) ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: cardDeco,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Step 2 — Execute Wipe',
                    style: GoogleFonts.inter(fontSize: 13.5, fontWeight: FontWeight.w700, color: NexusColors.textMain)),
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(Icons.check_circle_rounded, color: Colors.green, size: 16),
                    const SizedBox(width: 6),
                    Text('Password verified. Selected pool: ${_selectedPool?.key ?? '—'}',
                        style: GoogleFonts.inter(fontSize: 12, color: Colors.green)),
                  ],
                ),
                const SizedBox(height: 14),
                if (_wiping)
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const LinearProgressIndicator(
                          minHeight: 4,
                          backgroundColor: Colors.transparent,
                          color: Colors.redAccent,
                        ),
                        const SizedBox(height: 6),
                        Text('Performing safe multi-tier wipe (Local Hive, Outbox, Cloud, Desk Broadcast)…',
                            style: GoogleFonts.inter(fontSize: 11, fontStyle: FontStyle.italic, color: NexusColors.textSecondary)),
                      ],
                    ),
                  ),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red.shade700,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: Colors.red.shade900.withValues(alpha: 0.8),
                      disabledForegroundColor: Colors.white,
                      elevation: _wiping ? 0 : 2,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    icon: _wiping
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.2))
                        : const Icon(Icons.delete_forever_rounded, size: 20),
                    label: Text(
                      _wiping ? 'Wiping in progress… Please wait' : '🗑  WIPE ALL INVENTORY DETAILS',
                      style: GoogleFonts.inter(fontWeight: FontWeight.w700, fontSize: 13.5, letterSpacing: 0.3),
                    ),
                    onPressed: (_wiping || _selectedPool == null) ? null : _doWipe,
                  ),
                ),
              ],
            ),
          ),
        ],

        // Logs and Results
        if (_log.isNotEmpty || _result != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: NexusColors.cardBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: NexusColors.cardBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Wipe Activity Console', style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w700, color: NexusColors.textMain)),
                    if (_wiping)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(color: Colors.amber.shade900.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(6)),
                        child: Text('RUNNING', style: GoogleFonts.inter(fontSize: 10.5, fontWeight: FontWeight.w800, color: Colors.amber.shade400)),
                      )
                    else if (_result != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: _result!.hasErrors ? Colors.orange.shade900.withValues(alpha: 0.2) : Colors.green.shade900.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(_result!.hasErrors ? 'COMPLETED WITH ERRORS' : 'COMPLETED',
                            style: GoogleFonts.inter(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: _result!.hasErrors ? Colors.orange.shade400 : Colors.green.shade400,
                            )),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: NexusColors.cardBorder.withValues(alpha: 0.6)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: _log.map((l) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '▸  $l',
                        style: GoogleFonts.firaCode(fontSize: 11.5, color: NexusColors.textMain.withValues(alpha: 0.85), height: 1.3),
                      ),
                    )).toList(),
                  ),
                ),
                if (_result != null) ...[
                  const SizedBox(height: 14),
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  _ResultRow('Local medicine items wiped', '${_result!.itemsWiped}'),
                  _ResultRow('Local ledger movements cleared', '${_result!.movesWiped}'),
                  _ResultRow('Cloud Firestore documents deleted', '${_result!.cloudDocsDeleted}'),
                  if (_result!.hasErrors) ...[
                    const SizedBox(height: 8),
                    Text('Notes / Warnings (${_result!.errors.length}):',
                        style: GoogleFonts.inter(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.orange.shade400)),
                    ..._result!.errors.map((e) => Text('  • $e',
                        style: GoogleFonts.inter(fontSize: 11, color: Colors.orange.shade300))),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(
                        _result!.hasErrors ? Icons.info_outline_rounded : Icons.check_circle_rounded,
                        color: _result!.hasErrors ? Colors.orange : Colors.green,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _result!.hasErrors
                              ? 'Wipe finished. Check the notes above.'
                              : 'All inventory details successfully wiped & broadcast delivered to all desks.',
                          style: GoogleFonts.inter(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _result!.hasErrors ? Colors.orange : Colors.green,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _ResultRow extends StatelessWidget {
  final String label;
  final String value;
  const _ResultRow(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(child: Text(label, style: GoogleFonts.inter(fontSize: 12, color: NexusColors.textSecondary))),
          Text(value, style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w700, color: NexusColors.textMain)),
        ],
      ),
    );
  }
}



