// lib/pages/donations/donor_portal.dart
//
// Donor self-service portal (used by donors themselves).
// Restyled 2026-12-02 to the app theme (context.comfort) and the Office ERP
// kit: a friendly sign-in card, then a slim header, stat strip, a dense
// donations table and the household list. Sign-in, loading, profile update
// and audit logging are unchanged.

import 'package:gmwf/widgets/gmwf_logout.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:gmwf/pages/donations/donations_shared.dart';
import 'package:gmwf/models/donation_models.dart';

class DonorPortal extends StatefulWidget {
  const DonorPortal({super.key});

  @override
  State<DonorPortal> createState() => _DonorPortalState();
}

class _DonorPortalState extends State<DonorPortal> {
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  bool _isLoading = false;
  DonorRecord? _loggedDonor;
  List<DonationRecord> _donations = [];
  List<DonorRecord> _householdMembers = [];

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    final name = _nameController.text.trim();
    final phone = _phoneController.text.trim();

    if (name.isEmpty || phone.isEmpty) {
      _showSnack('Please enter both name and phone number');
      return;
    }

    setState(() => _isLoading = true);

    try {
      // 1. Search for donor in Firestore /donors collection
      final query = await FirebaseFirestore.instance
          .collection('donors')
          .where('phones', arrayContains: phone)
          .get();

      DonorRecord? match;
      for (var doc in query.docs) {
        final d = DonorRecord.fromMap(doc.data());
        if (d.name.toLowerCase() == name.toLowerCase()) {
          match = d;
          break;
        }
      }

      if (match == null) {
        // Try exact phone match if arrayContains failed for some reason (legacy storage)
        final query2 = await FirebaseFirestore.instance
            .collection('donors')
            .where('phone', isEqualTo: phone)
            .get();

        for (var doc in query2.docs) {
          final d = DonorRecord.fromMap(doc.data());
          if (d.name.toLowerCase() == name.toLowerCase()) {
            match = d;
            break;
          }
        }
      }

      if (match != null) {
        setState(() => _loggedDonor = match);
        await _loadDonorData(match!);
      } else {
        _showSnack('No matching donor record found. Please check your details.');
      }
    } catch (e) {
      _showSnack('Connection error: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _loadDonorData(DonorRecord donor) async {
    setState(() => _isLoading = true);
    try {
      // 1. Load donations across all branches (Collection Group Query)
      final donationsQuery = await FirebaseFirestore.instance
          .collectionGroup('donations')
          .where('donorId', isEqualTo: donor.id)
          .get();

      // collectionGroup returns both the branches/{b}/donations copy and the
      // top-level donations/ copy of each receipt; keep one per donation.
      final seen = <String>{};
      final List<DonationRecord> loadedDonations = [];
      for (final doc in donationsQuery.docs) {
        final data = doc.data();
        final key = (data['localId'] ?? doc.id).toString();
        if (!seen.add(key)) continue;
        loadedDonations.add(DonationRecord.fromMap(data, doc.id));
      }

      loadedDonations.sort((a, b) => b.date.compareTo(a.date));

      // 2. Load household members if applicable
      List<DonorRecord> members = [donor];
      if (donor.householdId != null && donor.householdId!.isNotEmpty) {
        final householdQuery = await FirebaseFirestore.instance
            .collection('donors')
            .where('householdId', isEqualTo: donor.householdId)
            .get();

        members = householdQuery.docs.map((doc) => DonorRecord.fromMap(doc.data())).toList();
      } else {
        // Search by phone for others sharing the same number
        final phoneQuery = await FirebaseFirestore.instance
            .collection('donors')
            .where('phones', arrayContains: donor.phone)
            .get();

        members = phoneQuery.docs.map((doc) => DonorRecord.fromMap(doc.data())).toList();
      }

      // If household members found, also load their donations?
      // For now, let's just focus on the primary donor but show others.

      setState(() {
        _donations = loadedDonations;
        _householdMembers = members;
      });
    } catch (e) {
      _showSnack('Error loading donation history: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _updateProfile() async {
    if (_loggedDonor == null) return;

    final name = _nameController.text.trim();
    final phone = _phoneController.text.trim();

    if (name.isEmpty || phone.isEmpty) return;

    setState(() => _isLoading = true);

    try {
      final oldData = _loggedDonor!.toMap();
      final updatedDonor = _loggedDonor!.copyWith(
        name: name,
        phones: [phone], // For simplicity, setting primary phone
        lastUpdatedAt: DateTime.now().toIso8601String(),
      );

      // 1. Update Firestore root /donors
      await FirebaseFirestore.instance
          .collection('donors')
          .doc(updatedDonor.id)
          .set(updatedDonor.toMap(), SetOptions(merge: true));

      // 2. Update Firestore branch specific donor record
      if (updatedDonor.branchId.isNotEmpty) {
        await FirebaseFirestore.instance
            .collection('branches')
            .doc(updatedDonor.branchId)
            .collection('donors')
            .doc(updatedDonor.id)
            .set(updatedDonor.toMap(), SetOptions(merge: true));
      }

      // 3. Log Audit Trail
      await _logAuditTrail(updatedDonor, oldData, updatedDonor.toMap());

      // 4. Update local state
      setState(() => _loggedDonor = updatedDonor);
      _showSnack('Profile updated successfully');
    } catch (e) {
      _showSnack('Update failed: $e');
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _logAuditTrail(DonorRecord donor, Map<String, dynamic> oldData, Map<String, dynamic> newData) async {
    final logId = DateTime.now().millisecondsSinceEpoch.toString();
    final log = AuditLogEntry(
      id: logId,
      collection: 'donors',
      documentId: donor.id,
      action: 'update',
      userId: 'donor_portal_${donor.id}',
      username: '${donor.name} (Donor)',
      timestamp: DateTime.now().toIso8601String(),
      branchId: donor.branchId,
      oldData: oldData,
      newData: newData,
      reason: 'Self-update via Donor Portal',
    );

    await FirebaseFirestore.instance
        .collection('global_audit_logs')
        .doc(logId)
        .set(log.toMap());
  }

  void _showSnack(String msg) {
    AppToast.showSnackBar(context, SnackBar(content: Text(msg)));
  }

  // ── Layout ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: _loggedDonor == null ? _buildLogin() : _buildDashboard(),
      ),
    );
  }

  Widget _buildLogin() {
    final c = context.comfort;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Gsp.sp5),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 28, 28, 8),
                child: Column(
                  children: [
                    Container(
                      width: 64,
                      height: 64,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: c.brandSoft, shape: BoxShape.circle),
                      child: Icon(Icons.volunteer_activism_rounded, color: c.brand, size: 32),
                    ),
                    const SizedBox(height: Gsp.sp4),
                    Text('GMWF Donor Portal', textAlign: TextAlign.center, style: GText.h2(c.textPrimary)),
                    const SizedBox(height: Gsp.sp1),
                    Text('Access your donation history and profile',
                        textAlign: TextAlign.center, style: GText.body2(c.textSecondary)),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(28, 20, 28, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildTextField(
                      controller: _nameController,
                      label: 'Full Name',
                      icon: Icons.person_rounded,
                      hint: 'As on your receipt',
                    ),
                    const SizedBox(height: Gsp.sp3),
                    _buildTextField(
                      controller: _phoneController,
                      label: 'Phone Number',
                      icon: Icons.phone_android_rounded,
                      hint: 'e.g. 03001234567',
                      keyboardType: TextInputType.phone,
                    ),
                    const SizedBox(height: Gsp.sp5),
                    SizedBox(
                      height: 48,
                      child: FilledButton(
                        onPressed: _isLoading ? null : _login,
                        child: _isLoading
                            ? SizedBox(width: 22, height: 22, child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2))
                            : const Text('Sign In'),
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(vertical: Gsp.sp3),
                decoration: BoxDecoration(color: c.surfaceSunken, border: Border(top: BorderSide(color: c.border))),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(GIcons.lock, size: 14, color: c.textMuted),
                    const SizedBox(width: Gsp.sp2),
                    Text('Secured by GMWF System', style: GText.caption(c.textMuted)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDashboard() {
    final c = context.comfort;
    final narrow = MediaQuery.sizeOf(context).width < 700;
    final pad = narrow ? Gsp.sp4 : OfficeErp.pagePad;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(),
        if (_isLoading) LinearProgressIndicator(minHeight: 2, color: c.brand, backgroundColor: c.surfaceSunken),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(pad),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1040),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildStatsSection(),
                    const SizedBox(height: Gsp.sp4),
                    _buildDonationsList(),
                    const SizedBox(height: Gsp.sp4),
                    _buildHouseholdSection(),
                    const SizedBox(height: Gsp.sp5),
                    Center(
                      child: Text('Official GMWF Donor Records', style: GText.caption(c.textMuted)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStatsSection() {
    final c = context.comfort;
    final totalAmount = _donations.fold<double>(0, (sum, d) => sum + d.amount);
    final count = _donations.length;
    final avg = count == 0 ? 0.0 : totalAmount / count;

    return OfficeErpStatStrip([
      OfficeErpStat(
        label: 'Total Contributed',
        value: 'PKR ${NumberFormat('#,###').format(totalAmount)}',
        icon: Icons.volunteer_activism_rounded,
        color: c.brand,
      ),
      OfficeErpStat(
        label: 'Donations Count',
        value: count.toString(),
        icon: GIcons.history,
        color: c.info,
      ),
      OfficeErpStat(
        label: 'Average Donation',
        value: 'PKR ${NumberFormat('#,###').format(avg)}',
        icon: GIcons.chart,
        color: c.accent,
      ),
    ]);
  }

  Widget _buildHeader() {
    final c = context.comfort;
    final donor = _loggedDonor!;
    final narrow = MediaQuery.sizeOf(context).width < 700;
    return Container(
      padding: EdgeInsetsDirectional.fromSTEB(narrow ? Gsp.sp4 : OfficeErp.pagePad, Gsp.sp3, narrow ? Gsp.sp3 : OfficeErp.pagePad, Gsp.sp3),
      decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: c.brandSoft, shape: BoxShape.circle),
            child: Text(donor.name.isNotEmpty ? donor.name[0].toUpperCase() : '?',
                style: GText.h3(c.brand)),
          ),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Donor Portal', style: GText.caption(c.textMuted)),
                Text(donor.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.h3(c.textPrimary)),
                Text(donor.phone, style: GText.caption(c.textSecondary)),
              ],
            ),
          ),
          if (narrow) ...[
            IconButton(
              tooltip: 'Edit Profile — Update your name and contact',
              onPressed: _showEditProfileDialog,
              icon: Icon(GIcons.edit, color: c.textSecondary),
            ),
            IconButton(
              tooltip: 'Support — Contact our foundation',
              onPressed: () => _showSnack('Support contact: 0331-8525333'),
              icon: Icon(Icons.help_outline_rounded, color: c.textSecondary),
            ),
          ] else ...[
            Tooltip(
              message: 'Update your name and contact',
              child: OutlinedButton.icon(
                onPressed: _showEditProfileDialog,
                icon: const Icon(Icons.edit_note_rounded, size: 18),
                label: const Text('Edit Profile'),
              ),
            ),
            const SizedBox(width: Gsp.sp2),
            Tooltip(
              message: 'Contact our foundation',
              child: OutlinedButton.icon(
                onPressed: () => _showSnack('Support contact: 0331-8525333'),
                icon: const Icon(Icons.help_outline_rounded, size: 18),
                label: const Text('Support'),
              ),
            ),
            const SizedBox(width: Gsp.sp2),
          ],
          GmwfLogoutButton(
            compact: true,
            onPressed: () async {
              if (!await confirmLogout(context, message: 'Are you sure you want to log out of the donor portal?')) return;
              if (mounted) setState(() => _loggedDonor = null);
            },
          ),
        ],
      ),
    );
  }

  void _showEditProfileDialog() {
    final nameEdit = TextEditingController(text: _loggedDonor!.name);
    final phoneEdit = TextEditingController(text: _loggedDonor!.phone);

    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460, maxHeight: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(8)),
                        child: Icon(Icons.edit_note_rounded, color: c.brand, size: 18),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Edit Profile',
                                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary)),
                            const SizedBox(height: 2),
                            Text('Update your name and contact', style: GText.caption(c.textSecondary)),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.pop(ctx),
                        icon: Icon(GIcons.close, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: nameEdit,
                          decoration: const InputDecoration(
                            labelText: 'Full Name',
                            prefixIcon: Icon(Icons.person_rounded, size: 18),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: phoneEdit,
                          keyboardType: TextInputType.phone,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
                          decoration: const InputDecoration(
                            labelText: 'Phone Number',
                            prefixIcon: Icon(Icons.phone_android_rounded, size: 18),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text('Updates will be recorded in the audit trail.', style: GText.caption(c.textMuted)),
                      ],
                    ),
                  ),
                ),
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
                      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                      FilledButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _nameController.text = nameEdit.text;
                          _phoneController.text = phoneEdit.text;
                          _updateProfile();
                        },
                        child: const Text('Save Changes'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _fmtDate(String raw) {
    final d = DateTime.tryParse(raw);
    return d == null ? raw : DateFormat('EEE, dd-MM-yyyy').format(d);
  }

  Widget _buildDonationsList() {
    final c = context.comfort;
    // Header + paging footer + up to one page of rows; the table scrolls inside
    // when a larger page size is picked.
    final visibleRows = _donations.length.clamp(1, 25);
    final tableHeight = OfficeErp.headerHeight + 40 + OfficeErp.rowHeight * visibleRows + 2;

    return OfficeErpCard(
      expand: false,
      title: 'My donations',
      subtitle: '${_donations.length} on record',
      actions: [OfficeErpChip('VERIFIED', color: c.success, icon: Icons.cloud_done_rounded)],
      child: _donations.isEmpty
          ? _buildEmptyHistory()
          : SizedBox(
              height: tableHeight,
              child: OfficeErpTable<DonationRecord>(
                rows: _donations,
                rowKey: (d) => '${d.receiptNo}|${d.date}|${d.amount}',
                minWidth: 560,
                columns: [
                  OfficeErpColumn(
                    label: 'Date',
                    flex: 3,
                    sortValue: (d) => d.date,
                    cell: (d) => OfficeErpCell.text(context, _fmtDate(d.date)),
                  ),
                  OfficeErpColumn(
                    label: 'Category',
                    flex: 3,
                    sortValue: (d) => d.category.label.toLowerCase(),
                    cell: (d) => OfficeErpCell.primary(
                      context,
                      d.category.label,
                      leading: Icon(d.category.icon, size: 18, color: c.textMuted),
                    ),
                  ),
                  OfficeErpColumn(
                    label: 'Receipt',
                    flex: 2,
                    sortValue: (d) => d.receiptNo,
                    cell: (d) => OfficeErpCell.mono(context, d.receiptNo.toUpperCase()),
                  ),
                  OfficeErpColumn(
                    label: 'Method',
                    flex: 2,
                    hideBelow: 720,
                    sortValue: (d) => d.paymentMethod.toLowerCase(),
                    cell: (d) => OfficeErpCell.text(context, d.paymentMethod.toUpperCase()),
                  ),
                  OfficeErpColumn(
                    label: 'Branch',
                    flex: 2,
                    hideBelow: 820,
                    sortValue: (d) => d.branchName.toLowerCase(),
                    cell: (d) => OfficeErpCell.text(context, d.branchName.toUpperCase()),
                  ),
                  OfficeErpColumn(
                    label: 'Amount',
                    flex: 2,
                    numeric: true,
                    sortValue: (d) => d.amount,
                    cell: (d) => OfficeErpCell.mono(context, 'PKR ${NumberFormat('#,###').format(d.amount)}', color: c.brandStrong),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildEmptyHistory() {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.all(Gsp.sp5),
      child: Column(
        children: [
          const GEmptyIllustration(
            GEmptyIllustrationKind.finance,
            size: 144,
            fallbackIcon: Icons.history_rounded,
          ),
          const SizedBox(height: Gsp.sp4),
          Text('No donation history found yet', textAlign: TextAlign.center, style: GText.body1Bold(c.textPrimary)),
          const SizedBox(height: Gsp.sp2),
          Text('If you recently donated, please wait for sync.', textAlign: TextAlign.center, style: GText.body2(c.textSecondary)),
        ],
      ),
    );
  }

  Widget _buildHouseholdSection() {
    if (_householdMembers.length <= 1) return const SizedBox.shrink();
    final c = context.comfort;

    return OfficeErpCard(
      expand: false,
      title: 'Household data',
      actions: [OfficeErpChip('LINKED ACCOUNTS', color: c.info)],
      child: Column(
        children: [
          for (final (i, m) in _householdMembers.indexed)
            Builder(builder: (context) {
              final isMe = m.id == _loggedDonor!.id;
              return Container(
                height: OfficeErp.rowHeight + 8,
                padding: const EdgeInsetsDirectional.symmetric(horizontal: Gsp.sp4),
                decoration: BoxDecoration(
                  color: isMe ? c.brandSoft : null,
                  border: i == 0 ? null : Border(top: BorderSide(color: c.border)),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: isMe ? c.surface : c.surfaceSunken, shape: BoxShape.circle),
                      child: Text(m.name.isNotEmpty ? m.name[0] : '?',
                          style: GText.label(isMe ? c.brand : c.textSecondary)),
                    ),
                    const SizedBox(width: Gsp.sp3),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(m.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: GText.body2Bold(isMe ? c.textPrimary : c.textSecondary)),
                          Text(m.phone, style: GText.caption(c.textMuted)),
                        ],
                      ),
                    ),
                    if (isMe) OfficeErpChip('YOU', color: c.brand),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    String? hint,
    TextInputType keyboardType = TextInputType.text,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      inputFormatters: keyboardType == TextInputType.phone
          ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)]
          : null,
      style: GText.body1(context.comfort.textPrimary),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: Icon(icon, size: 20),
      ),
    );
  }
}
