import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'dart:async';

import '../../../services/donations_local_storage.dart';
import '../donations_shared.dart';

class AddDonationDialog extends StatefulWidget {
  final String branchId;
  final String branchName;
  final String currentUsername;
  final String userId;
  final UserRole currentUserRole;

  const AddDonationDialog({
    super.key,
    required this.branchId,
    required this.branchName,
    required this.currentUsername,
    required this.userId,
    required this.currentUserRole,
  });

  @override
  State<AddDonationDialog> createState() => _AddDonationDialogState();
}

class _AddDonationDialogState extends State<AddDonationDialog> {
  final _formKey = GlobalKey<FormState>();
  
  // Donor Fields
  final _phoneCtrl = TextEditingController();
  final _nameCtrl  = TextEditingController();
  final _donorIdCtrl = TextEditingController();
  DonorRecord? _selectedDonor;
  bool _isNewDonor = false;
  bool _isAnonymous = false;

  // Donation Fields
  final _amountCtrl = TextEditingController();
  final _notesCtrl  = TextEditingController();
  final _goodsItemCtrl = TextEditingController();
  final _unitCtrl = TextEditingController();
  final _probableAmountCtrl = TextEditingController();

  DonationCategory _category = DonationCategory.gmwf;
  GmwfSubCategory? _gmwfSub = GmwfSubCategory.dasterkhwaan;
  DonationSubtype? _subtype = DonationSubtype.sadqaAtyaat;
  String _paymentMethod = 'Cash';
  String _entryType = 'cash'; // 'cash' or 'goods'
  final _bookReceiptNoCtrl = TextEditingController();
  DateTime _selectedDate = DateTime.now();

  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _nameCtrl.dispose();
    _donorIdCtrl.dispose();
    _amountCtrl.dispose();
    _notesCtrl.dispose();
    _goodsItemCtrl.dispose();
    _unitCtrl.dispose();
    _probableAmountCtrl.dispose();
    _bookReceiptNoCtrl.dispose();
    super.dispose();
  }

  void _onPhoneChanged(String val) {
    if (val.length >= 10) {
      final donor = DonationsLocalStorage.findDonorByPhone(val);
      if (donor != null) {
        setState(() {
          _selectedDonor = donor;
          _nameCtrl.text = donor.name;
          _donorIdCtrl.text = donor.id;
          _isNewDonor = false;
        });
      } else {
        if (_selectedDonor != null) {
          setState(() {
            _selectedDonor = null;
            _nameCtrl.clear();
            _donorIdCtrl.clear();
            _isNewDonor = true;
          });
        }
      }
    }
  }

  Future<void> _submit() async {
    if (_saving) return;
    if (!_formKey.currentState!.validate()) return;
    if (!_isAnonymous && _nameCtrl.text.trim().isEmpty) {
      setState(() => _error = 'Donor name is required.');
      return;
    }

    final amount = double.tryParse(_amountCtrl.text) ?? 0.0;
    if (_entryType == 'cash' && amount <= 0) {
      setState(() => _error = 'Amount must be greater than 0.');
      return;
    }

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (_selectedDate.isAfter(today)) {
      setState(() => _error = 'Donation date cannot be in the future.');
      return;
    }

    final manualReceipt = _bookReceiptNoCtrl.text.trim();
    if (manualReceipt.isNotEmpty && DonationsLocalStorage.isReceiptNoDuplicate(manualReceipt)) {
      setState(() => _error = 'Duplicate receipt number not allowed.');
      return;
    }

    setState(() { _saving = true; _error = null; });

    try {
      final data = {
        'donorName': _isAnonymous ? 'Walk-in Donor' : _nameCtrl.text.trim(),
        'phone': _isAnonymous ? '' : _phoneCtrl.text.trim(),
        'donorId': _isAnonymous ? '' : _donorIdCtrl.text.trim(),
        'isAnonymous': _isAnonymous,
        'amount': double.tryParse(_amountCtrl.text) ?? 0.0,
        'probableAmount': double.tryParse(_probableAmountCtrl.text),
        'categoryId': _category.name,
        'gmwfSubCategoryId': _gmwfSub?.name,
        'subtypeId': _subtype?.name,
        'entryType': _entryType,
        'goodsItem': _goodsItemCtrl.text.trim(),
        'unit': _unitCtrl.text.trim(),
        'paymentMethod': _paymentMethod,
        'notes': _notesCtrl.text.trim(),
        'recordedBy': widget.currentUsername,
        'collectorId': widget.userId,
        'status': kStatusPending, // Branch adds as pending by default
        'date': DateFormat('yyyy-MM-dd').format(_selectedDate),
        'timestamp': DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day, DateTime.now().hour, DateTime.now().minute, DateTime.now().second).toIso8601String(),
        if (_bookReceiptNoCtrl.text.trim().isNotEmpty) 'bookReceiptNo': _bookReceiptNoCtrl.text.trim(),
        'branchName': widget.branchName,
      };

      final record = await DonationsLocalStorage.saveDonation(
        branchId: widget.branchId,
        data: data,
      );

      if (mounted) Navigator.pop(context, record);
    } catch (e) {
      setState(() { _saving = false; _error = e.toString(); });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final sectionStyle = TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: c.textMuted, letterSpacing: 1);
    final labelStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.textPrimary);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.fromLTRB(24, 16, 12, 16),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.brand.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.add_circle_outline_rounded, color: c.brand, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text('New Donation Record',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.textPrimary)),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    tooltip: 'Close',
                    icon: Icon(Icons.close_rounded, size: 20, color: c.textMuted),
                  ),
                ],
              ),
            ),

            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Form(
                  key: _formKey,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_error != null)
                        Container(
                          padding: const EdgeInsets.all(12),
                          margin: const EdgeInsets.only(bottom: 20),
                          decoration: BoxDecoration(
                            color: c.danger.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.danger.withValues(alpha: 0.35)),
                          ),
                          child: Row(children: [
                            Icon(Icons.error_outline, color: c.danger, size: 16),
                            const SizedBox(width: 10),
                            Expanded(child: Text(_error!, style: TextStyle(color: c.textSecondary, fontSize: 13))),
                          ]),
                        ),

                      // ── Donor Information ──
                      Text('DONOR DETAILS', style: sectionStyle),
                      const SizedBox(height: 16),

                      Row(
                        children: [
                          Checkbox(
                            value: _isAnonymous,
                            onChanged: (v) => setState(() => _isAnonymous = v ?? false),
                          ),
                          Text('Walk-in Donor', style: labelStyle.copyWith(fontSize: 14)),
                        ],
                      ),
                      
                      if (!_isAnonymous) ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: _buildTextField(
                                label: 'Phone Number',
                                controller: _phoneCtrl,
                                icon: Icons.phone_android_rounded,
                                hint: '03xx-xxxxxxx',
                                onChanged: _onPhoneChanged,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              flex: 3,
                              child: _buildTextField(
                                label: 'Donor Name',
                                controller: _nameCtrl,
                                icon: Icons.person_outline_rounded,
                                hint: 'Enter name',
                                required: true,
                              ),
                            ),
                          ],
                        ),
                        if (_selectedDonor != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8, left: 4),
                            child: Row(children: [
                              Icon(Icons.verified_rounded, color: c.success, size: 14),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text('Found existing donor: ${_selectedDonor!.id}',
                                  style: TextStyle(color: c.success, fontSize: 11, fontWeight: FontWeight.w700)),
                              ),
                            ]),
                          ),
                      ],

                      const SizedBox(height: 32),

                      // ── Donation Type ──
                      Text('DONATION CATEGORY', style: sectionStyle),
                      const SizedBox(height: 16),
                      
                      Row(
                        children: [
                          _typeChip(DonationCategory.gmwf),
                          const SizedBox(width: 10),
                          _typeChip(DonationCategory.jamia),
                        ],
                      ),

                      if (_category == DonationCategory.gmwf) ...[
                        const SizedBox(height: 20),
                        Text('Department / Sub-Category', style: labelStyle),
                        const SizedBox(height: 8),
                        _buildGmwfSubGrid(),
                      ],

                      const SizedBox(height: 20),
                      Text('Purpose / Sub-Type', style: labelStyle),
                      const SizedBox(height: 8),
                      _buildSubtypeGrid(),

                      const SizedBox(height: 32),

                      // ── Amount & Mode ──
                      Text('AMOUNT & PAYMENT', style: sectionStyle),
                      const SizedBox(height: 16),

                      Row(
                        children: [
                          _entryTypeChip('cash', 'Cash (PKR)', Icons.payments_rounded),
                          const SizedBox(width: 10),
                          _entryTypeChip('goods', 'Goods / Ajnas', Icons.inventory_2_rounded),
                        ],
                      ),

                      const SizedBox(height: 20),
                      if (_entryType == 'cash')
                        _buildTextField(
                          label: 'Amount (PKR)',
                          controller: _amountCtrl,
                          icon: Icons.account_balance_wallet_rounded,
                          hint: '0.00',
                          keyboardType: TextInputType.number,
                          required: true,
                        )
                      else
                        Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: _buildTextField(
                                label: 'Item Name',
                                controller: _goodsItemCtrl,
                                icon: Icons.shopping_bag_outlined,
                                hint: 'e.g. Flour',
                                required: true,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _buildTextField(
                                label: 'Unit',
                                controller: _unitCtrl,
                                hint: 'kg/pc',
                              ),
                            ),
                          ],
                        ),
                      
                      if (_entryType == 'goods') ...[
                        const SizedBox(height: 12),
                        _buildTextField(
                          label: 'Estimated Value (Optional)',
                          controller: _probableAmountCtrl,
                          icon: Icons.calculate_outlined,
                          hint: '0.00',
                          keyboardType: TextInputType.number,
                        ),
                      ],

                      const SizedBox(height: 20),
                      Text('Payment Method', style: labelStyle),
                      const SizedBox(height: 8),
                      _buildPaymentMethodSelector(),

                      const SizedBox(height: 20),
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Donation Date', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.textSecondary)),
                                const SizedBox(height: 8),
                                InkWell(
                                  onTap: () async {
                                    final picked = await showGmwfDatePicker(
                                      context: context,
                                      initialDate: _selectedDate,
                                      firstDate: DateTime(2000),
                                      lastDate: DateTime.now(),
                                    );
                                    if (picked != null) {
                                      setState(() => _selectedDate = picked);
                                    }
                                  },
                                  borderRadius: BorderRadius.circular(12),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                                    decoration: BoxDecoration(
                                      color: c.surfaceSunken,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: c.border),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.calendar_today_rounded, size: 18, color: c.textMuted),
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Text(
                                            DateFormat('dd-MM-yyyy').format(_selectedDate),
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
                            child: _buildTextField(
                              label: 'Book Receipt # (Manual)',
                              controller: _bookReceiptNoCtrl,
                              icon: Icons.confirmation_number_outlined,
                              hint: 'e.g. B-12345',
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 20),
                      _buildTextField(
                        label: 'Notes',
                        controller: _notesCtrl,
                        icon: Icons.notes_rounded,
                        hint: 'Any additional details...',
                        maxLines: 2,
                      ),
                      
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),

            // Footer
            Container(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.border)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _saving ? null : () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _saving ? null : _submit,
                    child: _saving
                      ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2.5))
                      : const Text('Save Record'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextField({
    required String label,
    required TextEditingController controller,
    IconData? icon,
    String? hint,
    bool required = false,
    TextInputType keyboardType = TextInputType.text,
    int maxLines = 1,
    Function(String)? onChanged,
  }) {
    return TextFormField(
      controller: controller,
      keyboardType: keyboardType,
      inputFormatters: keyboardType == TextInputType.phone
          ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)]
          : null,
      maxLines: maxLines,
      onChanged: onChanged,
      validator: required ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null : null,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: icon != null ? Icon(icon, size: 18) : null,
      ),
    );
  }

  Widget _typeChip(DonationCategory cat) {
    final sel = _category == cat;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() {
          _category = cat;
          _subtype = null;
          if (cat == DonationCategory.jamia) {
            _gmwfSub = null;
          } else {
            _gmwfSub ??= GmwfSubCategory.general;
          }
        }),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: sel ? cat.color.withValues(alpha: 0.1) : context.comfort.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: sel ? cat.color : context.comfort.border, width: 1.5),
          ),
          child: Column(
            children: [
              Icon(cat.icon, color: sel ? cat.color : context.comfort.textMuted, size: 24),
              const SizedBox(height: 6),
              Text(cat.label, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: sel ? cat.color : context.comfort.textSecondary)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _entryTypeChip(String type, String label, IconData icon) {
    final sel = _entryType == type;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _entryType = type),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: sel ? context.comfort.brand.withValues(alpha: 0.10) : context.comfort.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: sel ? context.comfort.brand : context.comfort.border, width: 1.5),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: sel ? context.comfort.brand : context.comfort.textMuted),
              const SizedBox(width: 8),
              Flexible(
                child: Text(label, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: sel ? context.comfort.brand : context.comfort.textSecondary)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGmwfSubGrid() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: GmwfSubCategory.values.map((s) {
        final sel = _gmwfSub == s;
        return FilterChip(
          label: Text(s.label),
          selected: sel,
          onSelected: (v) => setState(() {
            _gmwfSub = s;
            _subtype = null;
          }),
          selectedColor: s.color.withValues(alpha: 0.2),
          checkmarkColor: s.color,
          labelStyle: TextStyle(fontSize: 12, fontWeight: sel ? FontWeight.w800 : FontWeight.w500, color: sel ? s.color : context.comfort.textSecondary),
          backgroundColor: context.comfort.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: sel ? s.color : context.comfort.border)),
        );
      }).toList(),
    );
  }

  Widget _buildSubtypeGrid() {
    final list = subtypesFor(category: _category, entryType: DonationEntryType.cash, gmwfSub: _gmwfSub);
    if (list.isEmpty) return Text('N/A', style: TextStyle(color: context.comfort.textMuted, fontSize: 12));
    
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: list.map((s) {
        final sel = _subtype == s;
        return FilterChip(
          label: Text(s.label),
          selected: sel,
          onSelected: (v) => setState(() => _subtype = s),
          selectedColor: s.color.withValues(alpha: 0.2),
          checkmarkColor: s.color,
          labelStyle: TextStyle(fontSize: 12, fontWeight: sel ? FontWeight.w800 : FontWeight.w500, color: sel ? s.color : context.comfort.textSecondary),
          backgroundColor: context.comfort.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: sel ? s.color : context.comfort.border)),
        );
      }).toList(),
    );
  }

  Widget _buildPaymentMethodSelector() {
    final methods = ['Cash', 'Cheque', 'Bank Deposit'];
    return Row(
      children: methods.map((m) {
        final sel = _paymentMethod == m;
        return Expanded(
          child: Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              label: Text(m),
              selected: sel,
              onSelected: (v) { if (v) setState(() => _paymentMethod = m); },
              selectedColor: context.comfort.brand,
              labelStyle: TextStyle(color: sel ? context.comfort.onBrand : context.comfort.textSecondary, fontSize: 12, fontWeight: FontWeight.w700),
              backgroundColor: context.comfort.surfaceSunken,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide.none),
              showCheckmark: false,
            ),
          ),
        );
      }).toList(),
    );
  }
}
