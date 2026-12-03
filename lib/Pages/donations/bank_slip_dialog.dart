// lib/pages/donations/bank_slip_dialog.dart
//
// Donor-centric Weekly Bank Slip Generator
// Allows selecting a donor and generates a slip based on their weekly donations.

import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:intl/intl.dart';

import 'package:gmwf/pages/donations/donations_shared.dart';
import 'package:gmwf/pages/office/shared_widgets.dart' show OfficeDayFirstDateField;
import 'package:gmwf/services/donations_local_storage.dart';
import 'package:gmwf/models/donation_models.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'package:share_plus/share_plus.dart';

class BankSlipDialog extends StatefulWidget {
  final String branchId;
  final String branchName;
  final String userId;
  final String username;

  const BankSlipDialog({
    super.key,
    required this.branchId,
    required this.branchName,
    required this.userId,
    required this.username,
  });

  @override
  State<BankSlipDialog> createState() => _BankSlipDialogState();
}

class _BankSlipDialogState extends State<BankSlipDialog> {
  // ── Step control ─────────────────────────────────────────────────────────
  int _step = 0; // 0 = select donor, 1 = configure slip

  // ── Donor selection ───────────────────────────────────────────────────────
  DonorRecord? _selectedDonor;
  final _donorSearch = TextEditingController();
  String _donorQuery = '';

  // ── Week ─────────────────────────────────────────────────────────────────
  DateTime _monday = DateTime.now().subtract(Duration(days: DateTime.now().weekday - 1));
  List<Map<String, dynamic>> _weeklyDonations = [];
  double _totalAmount = 0.0;
  bool _loading = false;

  // ── Form ──────────────────────────────────────────────────────────────────
  final _bankCtrl   = TextEditingController();
  final _accCtrl    = TextEditingController();
  final _slipCtrl   = TextEditingController();
  final _dateCtrl   = TextEditingController(text: DateFormat('yyyy-MM-dd').format(DateTime.now()));
  final _notesCtrl  = TextEditingController();
  final _formKey    = GlobalKey<FormState>();

  @override
  void dispose() {
    _donorSearch.dispose();
    _bankCtrl.dispose(); _accCtrl.dispose();
    _slipCtrl.dispose(); _dateCtrl.dispose(); _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadWeekData(DonorRecord donor) async {
    setState(() => _loading = true);
    final sunday = _monday.add(const Duration(days: 6));
    final from   = DateFormat('yyyy-MM-dd').format(_monday);
    final to     = DateFormat('yyyy-MM-dd').format(sunday);
    final phone  = donor.phone.replaceAll(RegExp(r'\D'), '');
    final all = DonationsLocalStorage.getAllDonations(widget.branchId);
    _weeklyDonations = all.map((d) => d.toMap()).where((d) {
      final date    = (d['date']   as String?) ?? '';
      final status  = (d['status'] as String?) ?? '';
      final isGoods = (d['entryType'] as String? ?? '') == 'goods';
      final dPhone  = (d['phone']  as String? ?? '').replaceAll(RegExp(r'\D'), '');
      return !isGoods &&
             status == 'received' &&
             dPhone == phone &&
             date.compareTo(from) >= 0 &&
             date.compareTo(to)   <= 0;
    }).toList();

    _totalAmount = _weeklyDonations.fold(0.0,
        (sum, d) => sum + ((d['amount'] as num?)?.toDouble() ?? 0.0));
    setState(() => _loading = false);
  }

  void _changeWeek(int weeks) {
    setState(() => _monday = _monday.add(Duration(days: weeks * 7)));
    if (_selectedDonor != null) _loadWeekData(_selectedDonor!);
  }

  void _selectDonor(DonorRecord donor) {
    setState(() {
      _selectedDonor = donor;
      _step = 1;
    });
    _loadWeekData(donor);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 540,
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: Column(
          children: [
            // ── Header ────────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(24, 20, 12, 12),
              child: Row(children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.brand.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.account_balance_rounded, color: c.brand, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Weekly Bank Slip',
                          style: TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w700, color: c.textPrimary)),
                      Text(
                        _step == 0
                            ? 'Step 1: Select a Donor'
                            : 'Step 2: Configure & Generate',
                        style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                if (_step == 1)
                  IconButton(
                    icon: Icon(GIcons.back, color: c.textMuted),
                    onPressed: () => setState(() { _step = 0; _selectedDonor = null; }),
                    tooltip: 'Back to donor selection',
                  ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(Icons.close_rounded, color: c.textMuted),
                ),
              ]),
            ),

            // ── Step indicator ────────────────────────────────────────────
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: c.border),
                  bottom: BorderSide(color: c.border),
                ),
              ),
              child: Row(children: [
                _StepDot(num: 1, active: _step == 0, done: _step > 0, color: c.brand),
                Expanded(child: Container(height: 2, color: _step > 0 ? c.brand : c.border)),
                _StepDot(num: 2, active: _step == 1, done: false, color: c.brand),
              ]),
            ),

            // ── Body ──────────────────────────────────────────────────────
            Expanded(
              child: _step == 0
                  ? _DonorSelector(
                      search: _donorSearch,
                      query: _donorQuery,
                      onQueryChanged: (q) => setState(() => _donorQuery = q),
                      onSelect: _selectDonor,
                      branchId: widget.branchId,
                    )
                  : _SlipForm(
                      donor:          _selectedDonor!,
                      monday:         _monday,
                      weeklyDonations: _weeklyDonations,
                      totalAmount:    _totalAmount,
                      loading:        _loading,
                      onChangeWeek:   _changeWeek,
                      bankCtrl:       _bankCtrl,
                      accCtrl:        _accCtrl,
                      slipCtrl:       _slipCtrl,
                      dateCtrl:       _dateCtrl,
                      notesCtrl:      _notesCtrl,
                      formKey:        _formKey,
                      onSave:         _save,
                    ),
            ),

            // ── Footer actions (shell of office/offboard_dialog.dart) ─────
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  if (_step == 1)
                    FilledButton.icon(
                      onPressed: (!_loading && _totalAmount > 0) ? _save : null,
                      icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                      label: const Text('Save & Preview PDF'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _save() async {
    final c = context.comfort;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_dateCtrl.text.trim().isEmpty) {
      AppToast.showSnackBar(context, const SnackBar(content: Text('Enter the deposit date as dd-mm-yyyy.')));
      return;
    }

    final slip = BankSlip(
      id:            'BS-${DateTime.now().millisecondsSinceEpoch}',
      branchId:      widget.branchId,
      weekStart:     DateFormat('yyyy-MM-dd').format(_monday),
      weekEnd:       DateFormat('yyyy-MM-dd').format(_monday.add(const Duration(days: 6))),
      amount:        _totalAmount,
      bankName:      _bankCtrl.text,
      accountNumber: _accCtrl.text,
      slipNumber:    _slipCtrl.text,
      depositDate:   _dateCtrl.text,
      imagePath:     '',
      uploadedBy:    widget.username,
      createdAt:     DateTime.now().toIso8601String(),
      notes:         _notesCtrl.text,
      donorId:       _selectedDonor?.id ?? '',
      donorName:     _selectedDonor?.name ?? '',
    );

    try {
      await DonationsLocalStorage.saveBankSlip(slip);
      
      // Auto-open PDF preview
      await _generateAndViewPdf(slip);

      if (mounted) {
        Navigator.pop(context);
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Row(children: [
              Icon(Icons.check_circle_rounded, color: c.onBrand, size: 16),
              const SizedBox(width: 8),
              const Text('Bank slip saved & PDF generated!'),
            ]),
            backgroundColor: c.success,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(DS.rMd)),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('Error: $e'),
            backgroundColor: c.danger,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _generateAndViewPdf(BankSlip slip) async {
    final phone = _selectedDonor!.phone.replaceAll(RegExp(r'\D'), '');
    final all = DonationsLocalStorage.getAllDonations(widget.branchId);
    final items = all.where((it) {
      return (it.phone.replaceAll(RegExp(r'\D'), '') == phone) &&
             (it.date.compareTo(slip.weekStart) >= 0) &&
             (it.date.compareTo(slip.weekEnd) <= 0) &&
             it.isReceived && it.isCash;
    }).toList();

    try {
      final bytes = await buildBankSlipPdf(slip: slip, items: items);
      await Share.shareXFiles(
        [XFile.fromData(bytes, name: 'GMWF-BankSlip-${slip.slipNumber}.pdf', mimeType: 'application/pdf')],
        text: 'Weekly Bank Slip - ${slip.donorName}',
      );
    } catch (e) {
      debugPrint('[BankSlipPDF] Error: $e');
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// STEP 1 — DONOR SELECTOR
// ─────────────────────────────────────────────────────────────────────────────

class _DonorSelector extends StatelessWidget {
  final TextEditingController search;
  final String query;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<DonorRecord> onSelect;
  final String branchId;

  const _DonorSelector({
    required this.search,
    required this.query,
    required this.onQueryChanged,
    required this.onSelect,
    required this.branchId,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Column(children: [
      // Search box
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
        child: TextField(
          controller: search,
          onChanged: (v) => onQueryChanged(v.trim().toLowerCase()),
          decoration: InputDecoration(
            hintText: 'Search donor by name or phone…',
            prefixIcon: Icon(Icons.search_rounded, color: c.textMuted, size: 18),
            suffixIcon: query.isNotEmpty
                ? IconButton(
                    icon: Icon(Icons.clear_rounded, size: 14, color: c.textMuted),
                    onPressed: () { search.clear(); onQueryChanged(''); },
                  )
                : null,
          ),
        ),
      ),
      // List
      Expanded(
        child: StreamBuilder<List<DonorRecord>>(
          stream: DonationsLocalStorage.streamAllDonors(branchId),
          builder: (context, snap) {
            final all = snap.data ?? [];
            final filtered = query.isEmpty
                ? all
                : all.where((d) =>
                    d.name.toLowerCase().contains(query) ||
                    d.phone.toLowerCase().contains(query)).toList();

            if (filtered.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(
                    query.isEmpty
                        ? 'No donors registered yet.\nAdd a donation with a phone number to auto-register.'
                        : 'No results for "$query"',
                    textAlign: TextAlign.center,
                    style: DS.body(color: c.textMuted),
                  ),
                ),
              );
            }

            return ListView.separated(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
              itemCount: filtered.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, i) {
                final d = filtered[i];
                final color = _avatarColor(c, d.name);
                return Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(DS.rLg),
                    onTap: () => onSelect(d),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: c.surfaceSunken,
                        borderRadius: BorderRadius.circular(DS.rLg),
                        border: Border.all(color: c.border),
                      ),
                      child: Row(children: [
                        Container(
                          width: 40, height: 40,
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.1),
                            shape: BoxShape.circle,
                          ),
                          child: Center(
                            child: Text(_initials(d.name),
                                style: DS.heading(color: color).copyWith(fontSize: 14)),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(d.name, style: DS.heading(color: c.textPrimary).copyWith(fontSize: 14)),
                              Text(d.phone.isNotEmpty ? d.phone : '—',
                                  style: DS.caption(color: c.textMuted).copyWith(fontSize: 11)),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: c.brand.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(DS.rSm),
                            border: Border.all(color: c.brand.withValues(alpha: 0.35)),
                          ),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(GIcons.forward, size: 12, color: c.brand),
                            const SizedBox(width: 4),
                            Text('Select', style: DS.label(color: c.brand).copyWith(fontSize: 11)),
                          ]),
                        ),
                      ]),
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    ]);
  }

  Color _avatarColor(GComfortColors c, String name) {
    final colors = [c.brand, c.warning, c.info, c.success];
    return colors[name.length % colors.length];
  }

  String _initials(String name) {
    final parts = name.trim().split(' ');
    if (parts.length >= 2) return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    return name.isNotEmpty ? name[0].toUpperCase() : '?';
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// STEP 2 — SLIP FORM
// ─────────────────────────────────────────────────────────────────────────────

class _SlipForm extends StatelessWidget {
  final DonorRecord donor;
  final DateTime monday;
  final List<Map<String, dynamic>> weeklyDonations;
  final double totalAmount;
  final bool loading;
  final ValueChanged<int> onChangeWeek;
  final TextEditingController bankCtrl, accCtrl, slipCtrl, dateCtrl, notesCtrl;
  final GlobalKey<FormState> formKey;
  final VoidCallback onSave;

  const _SlipForm({
    required this.donor,
    required this.monday,
    required this.weeklyDonations,
    required this.totalAmount,
    required this.loading,
    required this.onChangeWeek,
    required this.bankCtrl,
    required this.accCtrl,
    required this.slipCtrl,
    required this.dateCtrl,
    required this.notesCtrl,
    required this.formKey,
    required this.onSave,
  });

  @override
  Widget build(BuildContext context) {
    final c      = context.comfort;
    final sunday = monday.add(const Duration(days: 6));
    final weekStr = '${DateFormat("dd MMM").format(monday)} – ${DateFormat("dd MMM yyyy").format(sunday)}';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Donor highlight card
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: c.brand.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.brand.withValues(alpha: 0.35)),
            ),
            child: Row(children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: c.brand.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.person_rounded, color: c.brand, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Generating slip for', style: DS.label(color: c.textMuted).copyWith(fontSize: 10)),
                    Text(donor.name, style: DS.heading(color: c.textPrimary).copyWith(fontSize: 16)),
                    if (donor.phone.isNotEmpty)
                      Text(donor.phone, style: DS.caption(color: c.textMuted)),
                  ],
                ),
              ),
            ]),
          ),
          const SizedBox(height: 20),

          // Week Selector
          Container(
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: BorderRadius.circular(DS.rLg),
              border: Border.all(color: c.border),
            ),
            child: Row(children: [
              IconButton(onPressed: () => onChangeWeek(-1), icon: const Icon(GIcons.back), tooltip: 'Previous week'),
              Expanded(
                child: Column(children: [
                  Text('Week', style: DS.label(color: c.textMuted).copyWith(fontSize: 10)),
                  Text(weekStr, style: DS.heading(color: c.textPrimary).copyWith(fontSize: 13)),
                ]),
              ),
              IconButton(onPressed: () => onChangeWeek(1), icon: const Icon(GIcons.forward), tooltip: 'Next week'),
            ]),
          ),
          const SizedBox(height: 20),

          // Summary card
          if (loading)
            const Center(child: Padding(
              padding: EdgeInsets.all(32),
              child: CircularProgressIndicator(strokeWidth: 2),
            ))
          else ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: c.brand.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.brand.withValues(alpha: 0.35)),
              ),
              child: Column(children: [
                Text('WEEKLY COLLECTION',
                    style: DS.label(color: c.textMuted).copyWith(letterSpacing: 1.4, fontSize: 9)),
                const SizedBox(height: 6),
                Text(
                  'PKR ${NumberFormat('#,###').format(totalAmount)}',
                  style: DS.display(color: c.brand).copyWith(fontSize: 28),
                ),
                const SizedBox(height: 6),
                Text(
                  '${weeklyDonations.length} transactions verified as received',
                  style: DS.caption(color: c.textSecondary).copyWith(fontSize: 11),
                ),
              ]),
            ),

            if (weeklyDonations.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.warning.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                  ),
                  child: Row(children: [
                    Icon(Icons.info_outline_rounded, size: 16, color: c.warning),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'No received cash donations for this donor in the selected week.',
                        style: DS.caption(color: c.textSecondary).copyWith(fontSize: 11),
                      ),
                    ),
                  ]),
                ),
              ),

            const SizedBox(height: 24),

            // Form fields
            Form(
              key: formKey,
              child: Column(
                children: [
                  _Field('Bank Name', bankCtrl, Icons.business_rounded, context),
                  const SizedBox(height: 14),
                  _Field('Account Number', accCtrl, Icons.account_circle_rounded, context),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(child: _Field('Slip Number', slipCtrl, Icons.confirmation_num_rounded, context)),
                    const SizedBox(width: 12),
                    // dd-mm-yyyy on screen; dateCtrl keeps yyyy-MM-dd as before.
                    Expanded(child: OfficeDayFirstDateField(controller: dateCtrl, label: 'Deposit Date', icon: Icons.calendar_today_rounded)),
                  ]),
                  const SizedBox(height: 14),
                  _Field('Notes (Optional)', notesCtrl, Icons.notes_rounded, context, optional: true, maxLines: 2),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _Field(
    String label,
    TextEditingController ctrl,
    IconData icon,
    BuildContext context, {
    bool optional = false,
    int maxLines = 1,
  }) {
    final c = context.comfort;
    return TextFormField(
      controller: ctrl,
      maxLines: maxLines,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, size: 16, color: c.textMuted),
      ),
      validator: (v) => (!optional && (v == null || v.isEmpty)) ? 'Required' : null,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// STEP DOT INDICATOR
// ─────────────────────────────────────────────────────────────────────────────

class _StepDot extends StatelessWidget {
  final int num;
  final bool active, done;
  final Color color;
  const _StepDot({required this.num, required this.active, required this.done, required this.color});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final bg = done ? color : (active ? color : c.border);
    final fg = (active || done) ? c.onBrand : c.textMuted;
    return Container(
      width: 28, height: 28,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Center(
        child: done
            ? Icon(Icons.check_rounded, color: c.onBrand, size: 14)
            : Text('$num', style: DS.heading(color: fg).copyWith(fontSize: 12)),
      ),
    );
  }
}
