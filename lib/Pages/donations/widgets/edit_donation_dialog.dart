// lib/pages/donations/widgets/edit_donation_dialog.dart
//
// Edit Donation Dialog
// ─────────────────────────────────────────────────────────────────────────────
// • Loads existing donation data
// • Allows editing amount, category, subtype, notes, payment method
// • Requires a reason for the edit
// • Saves original data in editHistory array on the record
// • Updates Firestore + local storage atomically

import 'dart:async';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';

import '../../../models/donation_models.dart';
import '../../../services/donations_local_storage.dart';
import '../donations_shared.dart';

class EditDonationDialog extends StatefulWidget {
  final DonationRecord donation;
  final String currentUsername;
  final UserRole currentUserRole;

  const EditDonationDialog({
    super.key,
    required this.donation,
    required this.currentUsername,
    required this.currentUserRole,
  });

  @override
  State<EditDonationDialog> createState() => _EditDonationDialogState();
}

class _EditDonationDialogState extends State<EditDonationDialog> {
  final _formKey  = GlobalKey<FormState>();
  final _donorNameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _amountCtrl = TextEditingController();
  final _estimatedAmountCtrl = TextEditingController();
  final _reasonCtrl = TextEditingController();
  final _notesCtrl  = TextEditingController();
  final _goodsCtrl  = TextEditingController();

  DonationCategory? _selectedCategory;
  GmwfSubCategory?  _selectedGmwfSub;
  DonationSubtype?  _selectedSubtype;
  String _paymentMethod = 'Cash';
  bool   _saving        = false;
  String? _errorMessage;
  DateTime? _selectedDate;
  final _bookReceiptNoCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    final d = widget.donation;
    _donorNameCtrl.text = d.donorName;
    _phoneCtrl.text = d.phone;
    _amountCtrl.text  = d.amount > 0 ? d.amount.toStringAsFixed(d.amount % 1 == 0 ? 0 : 2) : '';
    final prob = d.probableAmount ?? 0.0;
    _estimatedAmountCtrl.text = prob > 0 ? prob.toStringAsFixed(prob % 1 == 0 ? 0 : 2) : '';
    if (d.isGoods && d.amount > 0 && prob == 0) {
      _estimatedAmountCtrl.text = d.amount.toStringAsFixed(d.amount % 1 == 0 ? 0 : 2);
    }
    _notesCtrl.text   = d.notes;
    _goodsCtrl.text   = d.goodsItem ?? '';
    _paymentMethod    = d.paymentMethod.isNotEmpty ? d.paymentMethod : 'Cash';
    _selectedCategory = d.category == DonationCategory.all ? DonationCategory.gmwf : d.category;
    _selectedGmwfSub  = d.gmwfSubCategory;
    _selectedSubtype  = d.subtype;
    _selectedDate     = DateTime.tryParse(d.date) ?? DateTime.now();
    _bookReceiptNoCtrl.text = d.bookReceiptNo ?? '';
  }

  @override
  void dispose() {
    _donorNameCtrl.dispose();
    _phoneCtrl.dispose();
    _amountCtrl.dispose();
    _estimatedAmountCtrl.dispose();
    _reasonCtrl.dispose();
    _notesCtrl.dispose();
    _goodsCtrl.dispose();
    _bookReceiptNoCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_reasonCtrl.text.trim().isEmpty) {
      setState(() => _errorMessage = 'Please provide a reason for this edit.');
      return;
    }

    setState(() { _saving = true; _errorMessage = null; });

    try {
      final d   = widget.donation;
      final now = DateTime.now().toIso8601String();

      // Snapshot of original values for the audit trail
      final originalSnapshot = {
        'amount':           d.amount,
        'probableAmount':   d.probableAmount,
        'donorName':        d.donorName,
        'phone':            d.phone,
        'categoryId':       d.categoryId,
        'gmwfSubCategoryId': d.gmwfSubCategoryId,
        'subtypeId':        d.subtypeId,
        'paymentMethod':    d.paymentMethod,
        'notes':            d.notes,
        'goodsItem':        d.goodsItem,
        'branchName':       d.branchName,
        'date':             d.date,
        'bookReceiptNo':    d.bookReceiptNo,
      };

      final editEntry = {
        'originalData': originalSnapshot,
        'reason':       _reasonCtrl.text.trim(),
        'editedBy':     widget.currentUsername,
        'editedAt':     now,
        'changes':      _buildChangeList(d),
      };

      // Compute new values
      final newDonorName = _donorNameCtrl.text.trim();
      final newDonorNameNorm = newDonorName.toLowerCase();
      final bool newIsAnonymous = newDonorNameNorm == 'anonymous' || newDonorNameNorm == 'valued donor' || newDonorNameNorm == 'walk-in donor';
      final newPhone = _phoneCtrl.text.trim();

      final newAmount    = d.isGoods ? 0.0 : (double.tryParse(_amountCtrl.text) ?? d.amount);
      final newProbable  = d.isGoods ? (double.tryParse(_estimatedAmountCtrl.text) ?? 0.0) : d.probableAmount;
      final newCatId     = _selectedCategory?.name ?? d.categoryId;
      final newGmwfSubId = _selectedGmwfSub?.name;
      final newSubtypeId = _selectedSubtype?.name;
      final newPayment   = _paymentMethod;
      final newNotes     = _notesCtrl.text.trim();
      final newGoodsItem = _goodsCtrl.text.trim();
      final newDate      = _selectedDate != null ? DateFormat('yyyy-MM-dd').format(_selectedDate!) : d.date;
      final newBookRcpt  = _bookReceiptNoCtrl.text.trim();
      final updatedHistory = [...(d.editHistory ?? []), editEntry];
      final nowUtc = DateTime.now().toUtc().toIso8601String();

      final updatedFields = <String, dynamic>{
        'amount':           newAmount,
        if (d.isGoods) 'probableAmount': newProbable,
        'donorName':        newDonorName,
        'isAnonymous':      newIsAnonymous,
        'phone':            newPhone,
        'categoryId':       newCatId,
        'gmwfSubCategoryId': newGmwfSubId,
        'subtypeId':        newSubtypeId,
        'paymentMethod':    newPayment,
        'notes':            newNotes,
        'date':             newDate,
        'bookReceiptNo':    newBookRcpt.isNotEmpty ? newBookRcpt : null,
        if (d.isGoods) 'goodsItem': newGoodsItem,
        'editedAt':         now,
        'editedBy':         widget.currentUsername,
        'editReason':       _reasonCtrl.text.trim(),
        'isEdited':         true,
        'editHistory':      updatedHistory,
        'lastUpdatedAt':    nowUtc,
      };

      // If donor is not anonymous/guest, update the donor registry name and phone
      final donorId = d.donorId;
      if (donorId.isNotEmpty && donorId != 'anonymous' && !donorId.startsWith('guest_')) {
        final active = DonationsLocalStorage.getDonorById(donorId);
        if (active != null) {
          var updatedDonor = active;
          bool changed = false;
          if (active.name != newDonorName) {
            updatedDonor = updatedDonor.copyWith(name: newDonorName);
            changed = true;
          }
          if (newPhone.isNotEmpty && !active.phones.contains(newPhone)) {
            updatedDonor = updatedDonor.copyWith(phones: [...active.phones, newPhone]);
            changed = true;
          }
          if (changed) {
            await DonationsLocalStorage.saveDonor(updatedDonor);
          }
        }
      }

      // ── Firestore update ────────────────────────────────────────────────
      if (d.firestoreId != null && d.firestoreId!.isNotEmpty) {
        final docRef = FirebaseFirestore.instance
            .collection('branches')
            .doc(d.branchId)
            .collection('donations')
            .doc(d.firestoreId);

        // Build the complete updated map from the donation record and edited fields
        final fullMap = {
          ...d.toMap(),
          ...updatedFields,
        }
          ..remove('id')
          ..remove('hiveKey')
          ..remove('syncStatus')
          ..remove('firestoreId')
          ..remove('editHistory');

        // Firestore write futures only complete on server ack, so offline this
        // would hang the dialog and the local save below would never run. The
        // SDK keeps the write queued; updateDonationField also queues it.
        try {
          await docRef.set({
            ...fullMap,
            'editHistory': FieldValue.arrayUnion([editEntry]),
          }, SetOptions(merge: true)).timeout(const Duration(seconds: 6));
        } on TimeoutException {
          debugPrint('[EditDonation] cloud write pending (offline), saving locally');
        }
      }

      // ── Local Hive update ───────────────────────────────────────────────
      await DonationsLocalStorage.updateDonationField(
        d.hiveKey,
        updatedFields,
        branchId: d.branchId,
      );

      if (mounted) {
        Navigator.pop(context, true); // true = refresh needed
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Row(children: [
              Icon(Icons.check_circle_rounded, color: context.comfort.onBrand, size: 16),
              const SizedBox(width: 8),
              const Text('Donation updated successfully'),
            ]),
            backgroundColor: context.comfort.brand,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        );
      }
    } catch (e) {
      setState(() {
        _saving = false;
        _errorMessage = 'Failed to save: $e';
      });
    }
  }

  List<Map<String, dynamic>> _buildChangeList(DonationRecord d) {
    final changes = <Map<String, dynamic>>[];

    final newDonorName = _donorNameCtrl.text.trim();
    if (newDonorName != d.donorName) {
      changes.add({'field': 'donorName', 'label': 'Donor Name', 'old': d.donorName, 'new': newDonorName});
    }

    final newPhone = _phoneCtrl.text.trim();
    if (newPhone != d.phone) {
      changes.add({'field': 'phone', 'label': 'Phone', 'old': d.phone, 'new': newPhone});
    }

    final newAmt = double.tryParse(_amountCtrl.text) ?? d.amount;
    if (!d.isGoods && newAmt != d.amount) {
      changes.add({'field': 'amount', 'label': 'Amount', 'old': d.amount, 'new': newAmt});
    }
    final newProbable = double.tryParse(_estimatedAmountCtrl.text) ?? 0.0;
    if (d.isGoods && newProbable != (d.probableAmount ?? 0.0)) {
      changes.add({'field': 'probableAmount', 'label': 'Est. Value', 'old': d.probableAmount ?? 0.0, 'new': newProbable});
    }
    final newCat = _selectedCategory?.name ?? d.categoryId;
    if (newCat != d.categoryId) {
      changes.add({'field': 'categoryId', 'label': 'Category', 'old': d.categoryId, 'new': newCat});
    }
    final newSub = _selectedGmwfSub?.name;
    if (newSub != d.gmwfSubCategoryId) {
      changes.add({'field': 'gmwfSubCategoryId', 'label': 'Programme', 'old': d.gmwfSubCategoryId ?? '', 'new': newSub ?? ''});
    }
    final newType = _selectedSubtype?.name;
    if (newType != d.subtypeId) {
      changes.add({'field': 'subtypeId', 'label': 'Purpose', 'old': d.subtypeId ?? '', 'new': newType ?? ''});
    }
    if (_paymentMethod != d.paymentMethod && !d.isGoods) {
      changes.add({'field': 'paymentMethod', 'label': 'Payment', 'old': d.paymentMethod, 'new': _paymentMethod});
    }
    final newDateStr = _selectedDate != null ? DateFormat('yyyy-MM-dd').format(_selectedDate!) : d.date;
    if (newDateStr != d.date) {
      changes.add({'field': 'date', 'label': 'Date', 'old': d.date, 'new': newDateStr});
    }
    final newBook = _bookReceiptNoCtrl.text.trim();
    if (newBook != (d.bookReceiptNo ?? '')) {
      changes.add({'field': 'bookReceiptNo', 'label': 'Book Receipt #', 'old': d.bookReceiptNo ?? '', 'new': newBook});
    }
    if (_notesCtrl.text.trim() != d.notes) {
      changes.add({'field': 'notes', 'label': 'Notes', 'old': d.notes, 'new': _notesCtrl.text.trim()});
    }
    if (d.isGoods && _goodsCtrl.text.trim() != (d.goodsItem ?? '')) {
      changes.add({'field': 'goodsItem', 'label': 'Goods', 'old': d.goodsItem ?? '', 'new': _goodsCtrl.text.trim()});
    }
    return changes;
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.donation;
    final c = context.comfort;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Header ──────────────────────────────────────────────────────
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.warning.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.edit_rounded, color: c.warning, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Edit Donation',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.textPrimary)),
                    Text(
                      'Receipt: ${cleanReceiptNumber(d.receiptNo)}  •  ${d.donorName}  •  ${d.branchName.isNotEmpty ? d.branchName : d.branchId}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: c.textSecondary),
                    ),
                  ]),
                ),
                IconButton(
                  tooltip: 'Close',
                  icon: Icon(Icons.close_rounded, color: c.textMuted, size: 20),
                  onPressed: () => Navigator.pop(context),
                ),
              ]),
            ),

            // ── Scrollable body ──────────────────────────────────────────────
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Error banner
                      if (_errorMessage != null) ...[
                        Container(
                          padding: const EdgeInsets.all(12),
                          margin: const EdgeInsets.only(bottom: 16),
                          decoration: BoxDecoration(
                            color: c.danger.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.danger.withValues(alpha: 0.35)),
                          ),
                          child: Row(children: [
                            Icon(Icons.error_outline_rounded, color: c.danger, size: 16),
                            const SizedBox(width: 8),
                            Expanded(child: Text(_errorMessage!,
                                style: TextStyle(color: c.textSecondary, fontSize: 12))),
                          ]),
                        ),
                      ],

                      // Reason (required — most prominent)
                      _sectionLabel('Reason for Edit *'),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _reasonCtrl,
                        maxLines: 2,
                        decoration: _inputDecoration(
                          hint: 'e.g. Amount was entered incorrectly, wrong category selected…',
                          icon: Icons.report_problem_rounded,
                          iconColor: c.warning,
                        ),
                        validator: (v) =>
                            (v == null || v.trim().isEmpty) ? 'Reason is required' : null,
                      ),

                      const SizedBox(height: 16),
                      // Donor Name (required)
                      _sectionLabel('Donor Name *'),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _donorNameCtrl,
                        decoration: _inputDecoration(
                          hint: 'Donor Name',
                          icon: Icons.person_rounded,
                        ),
                        validator: (v) =>
                            (v == null || v.trim().isEmpty) ? 'Donor Name is required' : null,
                      ),

                      const SizedBox(height: 16),
                      // Donor Phone (optional)
                      _sectionLabel('Donor Phone'),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _phoneCtrl,
                        keyboardType: TextInputType.phone,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
                        decoration: _inputDecoration(
                          hint: 'Donor Phone (e.g. 03001234567)',
                          icon: Icons.phone_rounded,
                        ),
                      ),

                      const SizedBox(height: 20),
                      Divider(color: c.border),
                      const SizedBox(height: 16),

                      // Amount (cash only)
                      if (!d.isGoods) ...[
                        _sectionLabel('Amount (PKR)'),
                        const SizedBox(height: 6),
                        TextFormField(
                          controller: _amountCtrl,
                          keyboardType:
                              const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                          ],
                          style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w700,
                              fontFamily: 'DMMono',
                              color: c.brand),
                          decoration: _inputDecoration(
                              hint: '0.00',
                              icon: Icons.payments_rounded,
                              iconColor: c.brand),
                          validator: (v) =>
                              (v == null || v.isEmpty || (double.tryParse(v) ?? 0) <= 0)
                                  ? 'Enter valid amount'
                                  : null,
                        ),
                        const SizedBox(height: 16),
                      ],

                      // Goods item
                      if (d.isGoods) ...[
                        _sectionLabel('Goods Description'),
                        const SizedBox(height: 6),
                        TextFormField(
                          controller: _goodsCtrl,
                          decoration: _inputDecoration(
                              hint: 'e.g. 50kg Flour, 2 Fans',
                              icon: Icons.inventory_2_rounded,
                              iconColor: c.info),
                        ),
                        const SizedBox(height: 16),
                        _sectionLabel('Estimated Amount (PKR)'),
                        const SizedBox(height: 6),
                        TextFormField(
                          controller: _estimatedAmountCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                          ],
                          decoration: _inputDecoration(
                              hint: '0.00',
                              icon: Icons.payments_rounded,
                              iconColor: c.success),
                        ),
                        const SizedBox(height: 16),
                      ],

                      // Category
                      _sectionLabel('Category'),
                      const SizedBox(height: 8),
                      Row(
                        children: DonationCategory.values
                            .where((dc) => dc != DonationCategory.all)
                            .map((cat) {
                          final sel = _selectedCategory == cat;
                          return Expanded(
                            child: GestureDetector(
                              onTap: () => setState(() {
                                _selectedCategory = cat;
                                _selectedGmwfSub  = null;
                                _selectedSubtype  = null;
                              }),
                              child: Container(
                                margin: const EdgeInsets.symmetric(horizontal: 4),
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                decoration: BoxDecoration(
                                  color: sel ? c.brandSoft : c.surface,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                      color: sel ? c.brand : c.border,
                                      width: sel ? 2 : 1),
                                ),
                                child: Column(children: [
                                  Icon(cat.icon,
                                      color: sel ? c.brand : c.textMuted, size: 20),
                                  const SizedBox(height: 4),
                                  Text(cat.label,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: sel ? c.brand : c.textSecondary)),
                                ]),
                              ),
                            ),
                          );
                        }).toList(),
                      ),

                      // GMWF sub-category
                      if (_selectedCategory == DonationCategory.gmwf) ...[
                        const SizedBox(height: 14),
                        _sectionLabel('GMWF Programme'),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8, runSpacing: 8,
                          children: GmwfSubCategory.values.map((sub) {
                            final sel = _selectedGmwfSub == sub;
                            return ChoiceChip(
                              label: Text(sub.label),
                              selected: sel,
                              onSelected: (v) => setState(() {
                                _selectedGmwfSub = v ? sub : null;
                                _selectedSubtype = null;
                              }),
                              selectedColor: c.brandSoft,
                              labelStyle: TextStyle(
                                  color: sel ? c.brand : c.textSecondary,
                                  fontWeight: sel ? FontWeight.w700 : null,
                                  fontSize: 12),
                            );
                          }).toList(),
                        ),
                      ],

                      // Subtype
                      if (_selectedCategory != null) ...[
                        const SizedBox(height: 14),
                        _sectionLabel('Purpose / Subtype'),
                        const SizedBox(height: 8),
                        Builder(builder: (_) {
                          final subtypes = subtypesFor(
                            category: _selectedCategory!,
                            entryType: d.isGoods
                                ? DonationEntryType.goods
                                : DonationEntryType.cash,
                            gmwfSub: _selectedGmwfSub,
                          );
                          if (subtypes.isEmpty) {
                            return Text('No subtypes for this selection.',
                                style: TextStyle(fontSize: 12, color: c.textMuted));
                          }
                          return Wrap(
                            spacing: 8, runSpacing: 8,
                            children: subtypes.map((st) {
                              final sel = _selectedSubtype == st;
                              return ChoiceChip(
                                label: Text(st.label),
                                selected: sel,
                                onSelected: (v) =>
                                    setState(() => _selectedSubtype = v ? st : null),
                                selectedColor: c.brandSoft,
                                labelStyle: TextStyle(
                                    color: sel ? c.brand : c.textSecondary,
                                    fontWeight: sel ? FontWeight.w700 : null,
                                    fontSize: 12),
                              );
                            }).toList(),
                          );
                        }),
                      ],

                      // Payment method (cash only)
                      if (!d.isGoods) ...[
                        const SizedBox(height: 16),
                        _sectionLabel('Payment Method'),
                        const SizedBox(height: 8),
                        Row(
                          children: ['Cash', 'Cheque', 'Bank Transfer'].map((m) =>
                            Expanded(
                              child: GestureDetector(
                                onTap: () => setState(() => _paymentMethod = m),
                                child: Container(
                                  margin: const EdgeInsets.symmetric(horizontal: 4),
                                  padding: const EdgeInsets.symmetric(vertical: 8),
                                  decoration: BoxDecoration(
                                    color: _paymentMethod == m
                                        ? c.brand
                                        : c.surface,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                        color: _paymentMethod == m
                                            ? c.brand
                                            : c.border),
                                  ),
                                  child: Center(
                                    child: Text(m,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: _paymentMethod == m
                                                ? c.onBrand
                                                : c.textSecondary)),
                                  ),
                                ),
                              ),
                            )).toList(),
                        ),
                      ],

                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _sectionLabel('Donation Date'),
                                const SizedBox(height: 6),
                                InkWell(
                                  onTap: () async {
                                    final picked = await showGmwfDatePicker(
                                      context: context,
                                      initialDate: _selectedDate ?? DateTime.now(),
                                      firstDate: DateTime(2000),
                                      lastDate: DateTime.now().add(const Duration(days: 365)),
                                    );
                                    if (picked != null) {
                                      setState(() => _selectedDate = picked);
                                    }
                                  },
                                  borderRadius: BorderRadius.circular(10),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                    decoration: BoxDecoration(
                                      color: c.surfaceSunken,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: c.border),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.calendar_today_rounded, size: 18, color: c.textMuted),
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Text(
                                            DateFormat('dd-MM-yyyy').format(_selectedDate ?? DateTime.now()),
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.textPrimary),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            flex: 3,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _sectionLabel('Book Receipt # (Manual)'),
                                const SizedBox(height: 6),
                                TextFormField(
                                  controller: _bookReceiptNoCtrl,
                                  decoration: _inputDecoration(
                                    hint: 'e.g. B-12345',
                                    icon: Icons.confirmation_number_outlined,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),

                      // Notes
                      const SizedBox(height: 16),
                      _sectionLabel('Notes (Optional)'),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _notesCtrl,
                        maxLines: 2,
                        decoration: _inputDecoration(
                            hint: 'Any notes or clarification…',
                            icon: Icons.notes_rounded),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // ── Bottom actions ───────────────────────────────────────────────
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: c.border))),
              child: Wrap(alignment: WrapAlignment.end, crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 8, children: [
                TextButton(
                  onPressed: _saving ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: c.onBrand))
                      : const Icon(Icons.save_rounded, size: 18),
                  label: Text(_saving ? 'Saving…' : 'Save Changes'),
                ),
              ]),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(String label) => Text(
        label,
        style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: context.comfort.textSecondary),
      );

  InputDecoration _inputDecoration(
      {required String hint, required IconData icon, Color? iconColor}) {
    return InputDecoration(
      hintText: hint,
      prefixIcon: Icon(icon, size: 18, color: iconColor),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// EDITED BADGE — shown on TransactionCard when donation.isEdited == true
// ─────────────────────────────────────────────────────────────────────────────

class EditedBadge extends StatelessWidget {
  const EditedBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.edit_rounded, size: 8, color: c.warning),
        const SizedBox(width: 3),
        Text(
          'EDITED',
          style: TextStyle(
              fontSize: 8,
              fontWeight: FontWeight.w800,
              color: c.warning,
              letterSpacing: 0.5),
        ),
      ]),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// EDIT HISTORY VIEWER — shown inside the details dialog
// ─────────────────────────────────────────────────────────────────────────────

class EditHistoryViewer extends StatelessWidget {
  final DonationRecord donation;
  const EditHistoryViewer({super.key, required this.donation});

  @override
  Widget build(BuildContext context) {
    final history = donation.editHistory ?? [];
    if (history.isEmpty) return const SizedBox.shrink();
    final tk = context.comfort;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Section header
        Container(
          margin: const EdgeInsets.only(top: 16, bottom: 10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tk.warning.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: tk.warning.withValues(alpha: 0.35)),
          ),
          child: Row(children: [
            Icon(Icons.history_rounded, color: tk.warning, size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Edit History (${history.length} edit${history.length > 1 ? 's' : ''})',
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: tk.textPrimary),
              ),
            ),
          ]),
        ),

        ...history.asMap().entries.map((e) {
          final idx     = e.key;
          final hist    = e.value;
          final changes = (hist['changes'] as List?)
                  ?.whereType<Map>()
                  .map((c) => Map<String, dynamic>.from(c))
                  .toList() ??
              [];
          final reason   = hist['reason']    as String? ?? 'No reason provided';
          final editedBy = hist['editedBy']  as String? ?? 'Unknown';
          final editedAt = hist['editedAt']  as String? ?? '';

          String fmtDate(String? raw) {
            try {
              return DateFormat('dd-MM-yyyy, hh:mm a')
                  .format(DateTime.parse(raw ?? ''));
            } catch (_) {
              return raw ?? '';
            }
          }

          String fmtVal(dynamic v) {
            if (v is double || v is int) {
              return 'PKR ${NumberFormat('#,##0').format(v)}';
            }
            return v?.toString() ?? '';
          }

          return Container(
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: tk.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tk.border),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              // Edit header row
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: tk.warning.withValues(alpha: 0.10),
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(10)),
                ),
                child: Row(children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                        color: tk.warning.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(4)),
                    child: Text('Edit ${idx + 1}',
                        style: TextStyle(
                            color: tk.warning,
                            fontSize: 10,
                            fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(fmtDate(editedAt),
                          style:
                              TextStyle(fontSize: 11, color: tk.textSecondary))),
                  Flexible(
                    child: Text('by $editedBy',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: tk.textSecondary)),
                  ),
                ]),
              ),

              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  // Reason
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                        color: tk.surfaceSunken,
                        borderRadius: BorderRadius.circular(6)),
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Icon(Icons.chat_bubble_outline_rounded,
                          size: 13, color: tk.textMuted),
                      const SizedBox(width: 6),
                      Expanded(
                          child: Text(reason,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: tk.textSecondary,
                                  fontStyle: FontStyle.italic))),
                    ]),
                  ),

                  if (changes.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text('Changes made:',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: tk.textSecondary)),
                    const SizedBox(height: 6),
                    ...changes.map((ch) => Padding(
                      padding: const EdgeInsets.only(bottom: 5),
                      child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        SizedBox(
                          width: 70,
                          child: Text(
                            (ch['label'] as String? ?? '').toUpperCase(),
                            style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                color: tk.textMuted),
                          ),
                        ),
                        Expanded(
                          child: Wrap(children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                  color: tk.danger.withValues(alpha: 0.10),
                                  borderRadius: BorderRadius.circular(4),
                                  border:
                                      Border.all(color: tk.danger.withValues(alpha: 0.35))),
                              child: Text(fmtVal(ch['old']),
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: tk.danger,
                                      decoration: TextDecoration.lineThrough)),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              child: Icon(GIcons.forward,
                                  size: 12, color: tk.textMuted),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                  color: tk.success.withValues(alpha: 0.10),
                                  borderRadius: BorderRadius.circular(4),
                                  border:
                                      Border.all(color: tk.success.withValues(alpha: 0.35))),
                              child: Text(fmtVal(ch['new']),
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: tk.success,
                                      fontWeight: FontWeight.w600)),
                            ),
                          ]),
                        ),
                      ]),
                    )),
                  ],
                ]),
              ),
            ]),
          );
        }),
      ],
    );
  }
}