import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/widgets/gmwf_notify.dart';
import 'dart:async';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:collection/collection.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../../../models/donation_models.dart';
import '../../../models/donation_box_models.dart';
import '../../../services/donations_local_storage.dart';
import '../../../services/donation_box_storage.dart';
import '../../../services/cloud_messaging_service.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/role_theme_provider.dart';
import '../../../utils/keyboard_focus_utils.dart';
import '../../../design/design_system.dart';
import '../donations_shared.dart';

enum DonorType { walkIn, registered, box }

/// How often a registered donor gave, and the last gift (for the suggestions).
class _DonorGifts {
  int count = 0;
  String lastDate = '';
  double lastAmount = 0;
}

class AddDonationWizard extends StatefulWidget {
  final String branchId;
  final String branchName;
  final String currentUsername;
  final String userId;
  final UserRole currentUserRole;

  const AddDonationWizard({
    super.key,
    required this.branchId,
    required this.branchName,
    required this.currentUsername,
    required this.userId,
    required this.currentUserRole,
  });

  @override
  State<AddDonationWizard> createState() => _AddDonationWizardState();
}

class _AddDonationWizardState extends State<AddDonationWizard> {
  /// Theme tokens (GMWF / Nexus / Twilight, light or dark). Builders that still
  /// receive the role theme use these for every colour.
  GComfortColors get c => context.comfort;

  final _formKey = GlobalKey<FormState>();

  // "More details" (paper receipt number, notes) is closed until asked for.
  bool _moreOpen = false;

  // Gifts of each registered donor on this PC, read once when the window opens.
  Map<String, _DonorGifts> _donorGifts = {};

  // Donor type
  DonorType _donorType = DonorType.walkIn;

  // Walk-in / Registered Donor fields
  final _nameCtrl = TextEditingController(text: 'Walk-in Donor');
  final _phoneCtrl = TextEditingController();
  final _donorIdCtrl = TextEditingController();
  DonorRecord? _selectedDonor;
  List<DonorRecord> _registeredDonors = [];

  // Focus nodes for smooth keyboard navigation
  final _nameFocus = FocusNode();
  final _phoneFocus = FocusNode();
  final _amountFocus = FocusNode();
  final _goodsItemFocus = FocusNode();
  final _unitFocus = FocusNode();
  final _probableAmountFocus = FocusNode();
  final _bookReceiptNoFocus = FocusNode();
  final _notesFocus = FocusNode();

  // Donation Box fields
  List<DonationBox> _availableBoxes = [];
  DonationBox? _selectedBox;

  // Category & Subtype
  DonationCategory _category = DonationCategory.gmwf;
  GmwfSubCategory? _gmwfSub = GmwfSubCategory.dasterkhwaan;
  DonationSubtype? _subtype = DonationSubtype.sadqaAtyaat;

  // Contribution details
  final _amountCtrl = TextEditingController();
  final _goodsItemCtrl = TextEditingController();
  final _unitCtrl = TextEditingController();
  final _probableAmountCtrl = TextEditingController();
  final _bookReceiptNoCtrl = TextEditingController();
  DateTime _selectedDate = DateTime.now();
  final String _entryType = 'cash'; // 'cash' or 'goods'
  String _paymentMethod = 'Cash';
  final _notesCtrl = TextEditingController();

  bool _saving = false;
  String? _error;
  DonationRecord? _completedRecord;

  final List<double> _quickAmounts = [500, 1000, 2000, 5000, 10000, 25000, 50000];

  List<DonorRecord> _matchingSuggestions = [];
  bool _showSuggestions = true;

  @override
  void initState() {
    super.initState();
    _loadData();
    _nameCtrl.addListener(_onDonorInputsChanged);
    _phoneCtrl.addListener(_onDonorInputsChanged);
  }

  void _loadData() {
    try {
      _registeredDonors = DonationsLocalStorage.getAllDonors();
    } catch (e, st) { logQuiet(e, st, 'add_donation_wizard#1'); }

    // One pass over the donations, not one per keystroke.
    try {
      final gifts = <String, _DonorGifts>{};
      for (final d in DonationsLocalStorage.getAllDonations('all')) {
        final id = d.donorId.trim();
        if (id.isEmpty || id == 'anonymous' || id.startsWith('guest_')) continue;
        final g = gifts.putIfAbsent(id, () => _DonorGifts());
        g.count++;
        if (d.date.compareTo(g.lastDate) >= 0) {
          g.lastDate = d.date;
          g.lastAmount = d.amount;
        }
      }
      _donorGifts = gifts;
    } catch (e, st) { logQuiet(e, st, 'add_donation_wizard#gifts'); }

    try {
      _availableBoxes = DonationBoxStorage.getBoxes(widget.branchId);
      if (_availableBoxes.isNotEmpty) {
        _selectedBox = _availableBoxes.first;
      }
    } catch (e, st) { logQuiet(e, st, 'add_donation_wizard#2'); }
  }

  void _resetForNewReceipt() {
    final preservedDate = _selectedDate;
    setState(() {
      _moreOpen = false;
      _completedRecord = null;
      _donorType = DonorType.walkIn;
      _nameCtrl.text = 'Walk-in Donor';
      _phoneCtrl.clear();
      _donorIdCtrl.clear();
      _selectedDonor = null;
      _amountCtrl.clear();
      _bookReceiptNoCtrl.clear();
      _notesCtrl.clear();
      _probableAmountCtrl.clear();
      _selectedDate = preservedDate;
      _paymentMethod = 'Cash';
      _category = DonationCategory.gmwf;
      _gmwfSub = GmwfSubCategory.dasterkhwaan;
      _subtype = DonationSubtype.sadqaAtyaat;
      _saving = false;
      _error = null;
      _matchingSuggestions = [];
      _loadData();
    });
  }

  @override
  void dispose() {
    _nameCtrl.removeListener(_onDonorInputsChanged);
    _phoneCtrl.removeListener(_onDonorInputsChanged);
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _donorIdCtrl.dispose();
    _nameFocus.dispose();
    _phoneFocus.dispose();
    _amountFocus.dispose();
    _goodsItemFocus.dispose();
    _unitFocus.dispose();
    _probableAmountFocus.dispose();
    _bookReceiptNoFocus.dispose();
    _notesFocus.dispose();
    _amountCtrl.dispose();
    _goodsItemCtrl.dispose();
    _unitCtrl.dispose();
    _probableAmountCtrl.dispose();
    _bookReceiptNoCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  void _onDonorTypeChanged(DonorType type) {
    setState(() {
      _donorType = type;
      _error = null;
      _matchingSuggestions = [];
      if (type == DonorType.walkIn) {
        _nameCtrl.text = 'Walk-in Donor';
        _phoneCtrl.clear();
        _donorIdCtrl.clear();
        _selectedDonor = null;
      } else if (type == DonorType.registered) {
        if (_selectedDonor != null) {
          _nameCtrl.text = _selectedDonor!.name;
          _phoneCtrl.text = _selectedDonor!.phones.isNotEmpty ? _selectedDonor!.phones.first : '';
          _donorIdCtrl.text = _selectedDonor!.id;
        } else {
          _nameCtrl.clear();
          _phoneCtrl.clear();
          _donorIdCtrl.clear();
        }
      } else if (type == DonorType.box) {
        // Auto lock to GMWF category
        _category = DonationCategory.gmwf;
        _gmwfSub = GmwfSubCategory.dasterkhwaan;
        _subtype = DonationSubtype.sadqaAtyaat;
        if (_selectedBox != null) {
          _nameCtrl.text = '${_selectedBox!.boxNumber} (${_selectedBox!.holderName})';
          _phoneCtrl.text = _selectedBox!.holderPhone;
        } else {
          _nameCtrl.text = 'Donation Box';
        }
      }
    });
  }

  void _onDonorInputsChanged() {
    if (_donorType == DonorType.box) return;
    if (_donorType == DonorType.walkIn) {
      // A walk-in whose phone is already a registered donor's: offer that donor,
      // so the same person is not entered twice.
      _updateSuggestions('', _phoneCtrl.text.trim());
      return;
    }

    final nameText = _nameCtrl.text.trim();
    final phoneText = _phoneCtrl.text.trim();

    // 1. Check exact match for BOTH name and phone
    if (nameText.isNotEmpty && phoneText.isNotEmpty) {
      final cleanPhone = phoneText.replaceAll(RegExp(r'\D'), '');
      final exactMatch = _registeredDonors.firstWhereOrNull((d) {
        final nameMatch = d.name.trim().toLowerCase() == nameText.toLowerCase();
        final phoneMatch = d.phones.any((p) => p.replaceAll(RegExp(r'\D'), '') == cleanPhone);
        return nameMatch && phoneMatch;
      });

      if (exactMatch != null && _selectedDonor?.id != exactMatch.id) {
        setState(() {
          _selectedDonor = exactMatch;
          _donorIdCtrl.text = exactMatch.id;
          _matchingSuggestions = [];
        });
        return;
      }
    }

    // 2. Check 11-digit exact phone match if no donor selected yet
    if (phoneText.length == 11 && _selectedDonor == null) {
      final cleanPhone = phoneText.replaceAll(RegExp(r'\D'), '');
      final phoneMatch = _registeredDonors.firstWhereOrNull((d) {
        return d.phones.any((p) => p.replaceAll(RegExp(r'\D'), '') == cleanPhone);
      });

      if (phoneMatch != null) {
        setState(() {
          _selectedDonor = phoneMatch;
          _donorIdCtrl.text = phoneMatch.id;
          if (nameText.isEmpty) {
            _nameCtrl.text = phoneMatch.name;
          }
          _matchingSuggestions = [];
        });
        return;
      }
    }

    // 3. If selected donor's name or phone was completely cleared or changed, un-link
    if (_selectedDonor != null) {
      final nameMatches = _selectedDonor!.name.trim().toLowerCase() == nameText.toLowerCase();
      final cleanPhone = phoneText.replaceAll(RegExp(r'\D'), '');
      final phoneMatches = phoneText.isEmpty || _selectedDonor!.phones.any((p) => p.replaceAll(RegExp(r'\D'), '') == cleanPhone);
      if (!nameMatches && !phoneMatches) {
        setState(() {
          _selectedDonor = null;
          _donorIdCtrl.clear();
        });
      }
    }

    // 4. Calculate live suggestions
    _updateSuggestions(nameText, phoneText);
  }

  void _updateSuggestions(String nameText, String phoneText) {
    if (_registeredDonors.isEmpty) {
      if (_matchingSuggestions.isNotEmpty) setState(() => _matchingSuggestions = []);
      return;
    }

    if (nameText.length < 2 && phoneText.length < 3) {
      if (_matchingSuggestions.isNotEmpty) setState(() => _matchingSuggestions = []);
      return;
    }

    final queryName = nameText.toLowerCase();
    final cleanPhone = phoneText.replaceAll(RegExp(r'\D'), '');

    final results = _registeredDonors.where((d) {
      if (_selectedDonor != null && d.id == _selectedDonor!.id) return false;
      final matchName = queryName.length >= 2 && d.name.toLowerCase().contains(queryName);
      final matchPhone = cleanPhone.length >= 3 && d.phones.any((p) => p.replaceAll(RegExp(r'\D'), '').contains(cleanPhone));
      return matchName || matchPhone;
    }).take(4).toList();

    setState(() {
      _matchingSuggestions = results;
      _showSuggestions = true;
    });
  }

  void _selectDonor(DonorRecord donor) {
    setState(() {
      _selectedDonor = donor;
      _nameCtrl.text = donor.name;
      _phoneCtrl.text = donor.phones.isNotEmpty ? donor.phones.first : '';
      _donorIdCtrl.text = donor.id;
      _matchingSuggestions = [];
      _showSuggestions = false;
      _error = null;
    });
  }

  /// From a walk-in: switch to Registered and link [donor].
  void _useRegisteredDonor(DonorRecord donor) {
    setState(() => _donorType = DonorType.registered);
    _selectDonor(donor);
  }

  void _unlinkDonor() {
    setState(() {
      _selectedDonor = null;
      _donorIdCtrl.clear();
      _matchingSuggestions = [];
    });
  }

  Future<void> _showDonorPickerDialog() async {
    final selected = await showDialog<DonorRecord>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _DonorPickerDialog(
        donors: _registeredDonors,
        currentlySelectedId: _selectedDonor?.id,
      ),
    );

    if (selected != null) {
      _selectDonor(selected);
    }
  }

  bool _validateStep(int step) {
    setState(() => _error = null);
    if (step == 0) {
      if (_donorType == DonorType.registered) {
        if (_nameCtrl.text.trim().isEmpty) {
          setState(() => _error = 'Please enter or select a registered donor name.');
          return false;
        }
      } else if (_donorType == DonorType.box) {
        if (_availableBoxes.isNotEmpty && _selectedBox == null) {
          setState(() => _error = 'Please select a donation box.');
          return false;
        }
      }
      return true;
    } else if (step == 1) {
      if (_category == DonationCategory.gmwf && _gmwfSub == null) {
        setState(() => _error = 'Please select a department/project.');
        return false;
      }
      return true;
    }
    return true;
  }

  Future<void> _submit() async {
    if (_saving) return; // Enter in the notes field + button click
    // The checks of the old steps (donor, then fund), now made on Save.
    if (!_validateStep(0) || !_validateStep(1)) return;
    setState(() => _error = null);

    final amount = double.tryParse(_amountCtrl.text) ?? 0.0;
    if (_entryType == 'cash' && amount <= 0) {
      setState(() => _error = 'Please enter a valid donation amount greater than 0.');
      return;
    }

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final selectedDay = DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day);
    if (selectedDay.isAfter(today)) {
      setState(() => _error = 'Donation date cannot be in the future.');
      return;
    }

    final manualReceipt = _bookReceiptNoCtrl.text.trim();
    if (manualReceipt.isNotEmpty && DonationsLocalStorage.isReceiptNoDuplicate(manualReceipt)) {
      setState(() => _error = 'Duplicate manual receipt number not allowed.');
      return;
    }

    setState(() => _saving = true);

    try {
      final isBox = _donorType == DonorType.box;
      final donorName = isBox
          ? (_selectedBox != null ? '${_selectedBox!.boxNumber} - ${_selectedBox!.holderName}' : 'Donation Box')
          : (_donorType == DonorType.walkIn ? (_nameCtrl.text.trim().isEmpty ? 'Walk-in Donor' : _nameCtrl.text.trim()) : _nameCtrl.text.trim());

      final data = <String, dynamic>{
        'donorName': donorName,
        'phone': isBox ? (_selectedBox?.holderPhone ?? '') : _phoneCtrl.text.trim(),
        'donorId': isBox ? (_selectedBox?.id ?? '') : (_donorType == DonorType.registered ? _donorIdCtrl.text.trim() : ''),
        'isAnonymous': _donorType == DonorType.walkIn,
        'isBoxDonation': isBox,
        'boxId': isBox ? _selectedBox?.id : null,
        'boxNumber': isBox ? _selectedBox?.boxNumber : null,
        'amount': amount,
        'probableAmount': double.tryParse(_probableAmountCtrl.text),
        'categoryId': isBox ? DonationCategory.gmwf.name : _category.name,
        'gmwfSubCategoryId': isBox ? GmwfSubCategory.dasterkhwaan.name : (_category == DonationCategory.gmwf ? _gmwfSub?.name : null),
        'subtypeId': isBox ? DonationSubtype.sadqaAtyaat.name : _subtype?.name,
        'entryType': _entryType,
        'goodsItem': _goodsItemCtrl.text.trim(),
        'unit': _unitCtrl.text.trim(),
        'paymentMethod': _paymentMethod,
        'notes': isBox
            ? ('Donation Box Collection: ${_selectedBox?.boxNumber ?? ""} ${_notesCtrl.text.trim()}'.trim())
            : _notesCtrl.text.trim(),
        'recordedBy': widget.currentUsername,
        'collectorId': widget.userId,
        'recordedByRole': widget.currentUserRole.name,
        'status': widget.currentUserRole.canMarkReceived ? DonationStatus.received : DonationStatus.pending,
        'date': DateFormat('yyyy-MM-dd').format(_selectedDate),
        'timestamp': DateTime(
          _selectedDate.year,
          _selectedDate.month,
          _selectedDate.day,
          DateTime.now().hour,
          DateTime.now().minute,
          DateTime.now().second,
        ).toIso8601String(),
        if (_bookReceiptNoCtrl.text.trim().isNotEmpty) 'bookReceiptNo': _bookReceiptNoCtrl.text.trim(),
        'branchName': widget.branchName,
      };

      // If Box collection, record opening in DonationBoxStorage
      if (isBox && _selectedBox != null && amount > 0) {
        try {
          final opening = BoxOpening(
            id: const Uuid().v4(),
            boxId: _selectedBox!.id,
            boxNumber: _selectedBox!.boxNumber,
            branchId: widget.branchId,
            branchName: widget.branchName,
            openDate: DateFormat('yyyy-MM-dd').format(_selectedDate),
            amount: amount,
            collectedBy: widget.currentUsername,
            notes: 'Recorded via New Receipt',
            physicalReceiptNo: _bookReceiptNoCtrl.text.trim().isNotEmpty ? _bookReceiptNoCtrl.text.trim() : null,
          );
          await DonationBoxStorage.saveOpening(opening);
        } catch (boxErr) {
          debugPrint('[AddDonationWizard] Failed to record box opening: $boxErr');
        }
      }

      final record = await DonationsLocalStorage.saveDonation(
        branchId: widget.branchId,
        data: data,
      );

      // Trigger targeted verification notification to Cashiers/Finance/Admins if recorded as pending
      if (record.status == DonationStatus.pending) {
        unawaited(CloudMessagingService().dispatchDonationVerificationAlert(
          branchId: widget.branchId,
          receiptNo: record.receiptNo.isNotEmpty ? record.receiptNo : record.localId,
          donorName: record.donorName.isNotEmpty ? record.donorName : 'Walk-in Donor',
          amount: record.amount,
          collectorName: widget.currentUsername,
        ));
      }

      if (mounted) {
        setState(() {
          _saving = false;
          _completedRecord = record;
        });
      }
    } catch (e) {
      setState(() {
        _saving = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);
    final isMobile = GBreakpoint.isMobile(context);

    return Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: EdgeInsets.symmetric(
        horizontal: isMobile ? 10 : 20,
        vertical: isMobile ? 14 : 24,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 600,
          maxHeight: MediaQuery.of(context).size.height * 0.92,
        ),
        child: SizedBox(
          width: 600,
          child: _completedRecord != null
              ? _buildReceiptSuccessView(t, isMobile)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // ── Top Header Bar ──
                    _buildHeader(t),

                    // ── Main Step Body ──
                    Flexible(
                      child: FormKeyboardNavigation(
                        onFormSubmit: _saving ? null : _submit,
                        child: SingleChildScrollView(
                          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                          physics: const ClampingScrollPhysics(),
                          padding: EdgeInsets.fromLTRB(isMobile ? 14 : 20, 16, isMobile ? 14 : 20, 16),
                          child: Form(
                            key: _formKey,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (_error != null) _buildErrorBanner(t),
                                _buildOnePage(isMobile),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                    // ── Bottom Action Navigation Footer ──
                    _buildFooter(isMobile),
                  ],
                ),
        ),
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // UI Component Builders
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildHeader(RoleThemeData t) {
    final now = DateTime.now();
    final isBackdated = _selectedDate.year != now.year ||
        _selectedDate.month != now.month ||
        _selectedDate.day != now.day;
    final c = context.comfort;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.border, width: 1)),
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
            child: Icon(Icons.receipt_long_rounded, color: c.brand, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'New Donation Receipt',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary,
                  ),
                ),
                Text(
                  widget.branchName.isNotEmpty ? widget.branchName : 'GMWF Donations Hub',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                ),
              ],
            ),
          ),
          // Date Chip (Supports selecting previous dates anytime)
          InkWell(
            onTap: () async {
              final picked = await showGmwfDatePicker(
                context: context,
                initialDate: _selectedDate,
                firstDate: DateTime(2020),
                lastDate: DateTime.now(),
              );
              if (picked != null) setState(() => _selectedDate = picked);
            },
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: isBackdated ? c.warning.withValues(alpha: 0.10) : c.brand.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isBackdated ? c.warning.withValues(alpha: 0.35) : c.brand.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.calendar_month_rounded,
                    size: 14,
                    color: isBackdated ? c.warning : c.brand,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    DateFormat('dd-MM-yyyy').format(_selectedDate),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                      color: isBackdated ? c.warning : c.textPrimary,
                    ),
                  ),
                  if (isBackdated) ...[
                    const SizedBox(width: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: c.warning.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        'Past',
                        style: TextStyle(fontSize: 8.5, fontWeight: FontWeight.bold, color: c.warning),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: Icon(Icons.close_rounded, color: c.textMuted, size: 20),
            tooltip: 'Close',
            splashRadius: 20,
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(RoleThemeData t) {
    final c = context.comfort;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: c.danger.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.danger.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: c.danger, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: TextStyle(color: c.textSecondary, fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // One page (2026-12-22): amount, donor, fund, payment, more details.
  // The three steps (Donor → Cause → Payment) became one scrolling page; the
  // fields, the checks and what is saved are the same.
  // ───────────────────────────────────────────────────────────────────────────

  InputDecoration _dec(String label, {String? hint, IconData? icon, Widget? suffix}) {
    final border = OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border));
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: TextStyle(color: c.textSecondary, fontSize: 12),
      hintStyle: TextStyle(color: c.textMuted, fontSize: 12),
      prefixIcon: icon == null ? null : Icon(icon, color: c.brand, size: 18),
      suffixIcon: suffix,
      isDense: true,
      border: border,
      enabledBorder: border,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    );
  }

  Widget _sectionLabel(String text, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Icon(icon, size: 15, color: c.textSecondary),
        const SizedBox(width: 6),
        Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.textSecondary)),
      ]),
    );
  }

  /// One labelled choice (icon + word); the chosen one is filled.
  Widget _choice({required String label, required IconData icon, required bool selected, required VoidCallback onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? c.brand.withValues(alpha: 0.12) : c.surfaceSunken,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? c.brand : c.border, width: selected ? 1.6 : 1),
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(selected ? Icons.check_circle_rounded : icon, size: 16, color: selected ? c.brand : c.textSecondary),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: selected ? c.brand : c.textPrimary,
              ),
            ),
          ),
        ]),
      ),
    );
  }

  /// Choices in rows of [perRow], all the same width.
  Widget _choiceGrid(List<Widget> choices, int perRow) {
    final rows = <Widget>[];
    for (var i = 0; i < choices.length; i += perRow) {
      final part = choices.sublist(i, i + perRow > choices.length ? choices.length : i + perRow);
      if (rows.isNotEmpty) rows.add(const SizedBox(height: 8));
      rows.add(Row(children: [
        for (final (j, w) in part.indexed) ...[
          if (j > 0) const SizedBox(width: 8),
          Expanded(child: w),
        ],
        // Keep a short last row in line with the rows above it.
        for (var k = part.length; k < perRow; k++) ...[const SizedBox(width: 8), const Expanded(child: SizedBox())],
      ]));
    }
    return Column(mainAxisSize: MainAxisSize.min, children: rows);
  }

  /// Two fields side by side; one under the other on a phone.
  Widget _pair(bool isMobile, Widget a, Widget b) {
    if (isMobile) {
      return Column(mainAxisSize: MainAxisSize.min, children: [a, const SizedBox(height: 10), b]);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: a),
      const SizedBox(width: 10),
      Expanded(child: b),
    ]);
  }

  void _afterAmount() {
    if (_donorType == DonorType.registered) {
      FocusScope.of(context).requestFocus(_nameFocus);
    } else if (_donorType == DonorType.walkIn) {
      FocusScope.of(context).requestFocus(_phoneFocus);
    } else {
      _submit();
    }
  }

  Widget _buildOnePage(bool isMobile) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildAmountSection(),
        const SizedBox(height: 16),
        _buildDonorSection(isMobile),
        if (_donorType != DonorType.box) ...[
          const SizedBox(height: 16),
          _buildFundSection(isMobile),
        ],
        const SizedBox(height: 16),
        _buildPaymentSection(isMobile),
        const SizedBox(height: 12),
        _buildMoreDetails(isMobile),
      ],
    );
  }

  // ── Amount ──────────────────────────────────────────────────────────────────

  Widget _buildAmountSection() {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      TextFormField(
        controller: _amountCtrl,
        focusNode: _amountFocus,
        textInputAction: TextInputAction.next,
        onFieldSubmitted: (_) => _afterAmount(),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d+\.?\d{0,2}'))],
        autofocus: true,
        style: TextStyle(color: c.textPrimary, fontSize: 22, fontWeight: FontWeight.w900),
        decoration: InputDecoration(
          labelText: 'Donation Amount (PKR) *',
          labelStyle: TextStyle(color: c.textSecondary, fontSize: 13),
          prefixText: 'PKR  ',
          prefixStyle: TextStyle(color: c.brand, fontWeight: FontWeight.bold, fontSize: 18),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: c.border)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: c.border)),
          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: c.brand, width: 2)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        ),
        onChanged: (_) => setState(() {}),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: _quickAmounts.map((amt) {
          final fmt = NumberFormat('#,##0').format(amt);
          final isSelected = _amountCtrl.text == amt.toInt().toString();
          return InkWell(
            onTap: () => setState(() => _amountCtrl.text = amt.toInt().toString()),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: isSelected ? c.brand : c.surfaceSunken,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: isSelected ? c.brand : c.border),
              ),
              child: Text(
                fmt,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                  color: isSelected ? c.onBrand : c.textPrimary,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    ]);
  }

  // ── Donor ───────────────────────────────────────────────────────────────────

  Widget _buildDonorSection(bool isMobile) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      _sectionLabel('Who is giving?', Icons.person_outline_rounded),
      _choiceGrid([
        _choice(
          label: 'Walk-in',
          icon: Icons.directions_walk_rounded,
          selected: _donorType == DonorType.walkIn,
          onTap: () => _onDonorTypeChanged(DonorType.walkIn),
        ),
        _choice(
          label: isMobile ? 'Registered' : 'Registered donor',
          icon: Icons.badge_rounded,
          selected: _donorType == DonorType.registered,
          onTap: () => _onDonorTypeChanged(DonorType.registered),
        ),
        _choice(
          label: isMobile ? 'Box' : 'Donation box',
          icon: Icons.inventory_2_rounded,
          selected: _donorType == DonorType.box,
          onTap: () => _onDonorTypeChanged(DonorType.box),
        ),
      ], 3),
      const SizedBox(height: 10),
      if (_donorType == DonorType.walkIn) ...[
        TextFormField(
          controller: _phoneCtrl,
          focusNode: _phoneFocus,
          scrollPadding: const EdgeInsets.only(bottom: 140),
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => _submit(),
          keyboardType: TextInputType.phone,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
          style: TextStyle(color: c.textPrimary, fontSize: 13.5),
          decoration: _dec('Phone number (optional, for the WhatsApp receipt)', hint: '03001234567', icon: Icons.phone_outlined),
        ),
        if (_matchingSuggestions.isNotEmpty && _showSuggestions) ...[
          const SizedBox(height: 8),
          _buildSuggestions(
            heading: _matchingSuggestions.length == 1
                ? 'This number belongs to a registered donor'
                : 'This number matches registered donors',
            action: 'Use this donor',
            onPick: _useRegisteredDonor,
          ),
        ],
      ] else if (_donorType == DonorType.registered) ...[
        if (_selectedDonor != null) _buildLinkedDonor(),
        _pair(
          isMobile,
          TextFormField(
            controller: _nameCtrl,
            focusNode: _nameFocus,
            textInputAction: TextInputAction.next,
            onFieldSubmitted: (_) => FocusScope.of(context).requestFocus(_phoneFocus),
            style: TextStyle(color: c.textPrimary, fontSize: 13.5, fontWeight: FontWeight.bold),
            decoration: _dec(
              'Donor full name *',
              hint: 'Type a name',
              icon: Icons.person_outline_rounded,
              suffix: _selectedDonor != null
                  ? Padding(
                      padding: const EdgeInsetsDirectional.only(end: 10),
                      child: Icon(Icons.verified_rounded, color: c.success, size: 18),
                    )
                  : null,
            ),
          ),
          TextFormField(
            controller: _phoneCtrl,
            focusNode: _phoneFocus,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _submit(),
            keyboardType: TextInputType.phone,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
            style: TextStyle(color: c.textPrimary, fontSize: 13.5),
            decoration: _dec('Phone number (11 digits)', hint: '03001234567', icon: Icons.phone_outlined),
          ),
        ),
        if (_matchingSuggestions.isNotEmpty && _showSuggestions) ...[
          const SizedBox(height: 8),
          _buildSuggestions(
            heading: 'Already registered (${_matchingSuggestions.length})',
            action: 'Select',
            onPick: _selectDonor,
          ),
        ],
        if (_selectedDonor == null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _showDonorPickerDialog,
              icon: const Icon(Icons.search_rounded, size: 16),
              label: Text('Search all ${_registeredDonors.length} registered donors'),
            ),
          ),
      ] else ...[
        if (_availableBoxes.isEmpty)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.warning.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.warning.withValues(alpha: 0.3)),
            ),
            child: Row(children: [
              Icon(Icons.info_outline_rounded, color: c.warning, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'No active donation boxes found for this branch. It is saved as "Donation Box".',
                  style: TextStyle(color: c.textPrimary, fontSize: 12),
                ),
              ),
            ]),
          )
        else
          GmwfSelectField<DonationBox>(
            label: 'Donation box',
            hint: 'Select donation box',
            icon: Icons.inventory_2_rounded,
            value: _selectedBox,
            menuWidth: 360,
            items: [
              for (final box in _availableBoxes)
                GmwfSelectItem(
                  box,
                  '${box.boxNumber} — ${box.holderName}${box.area.isNotEmpty ? ' • ${box.area}' : ''}',
                ),
            ],
            onChanged: (box) {
              setState(() {
                _selectedBox = box;
                _nameCtrl.text = '${box.boxNumber} (${box.holderName})';
                _phoneCtrl.text = box.holderPhone;
              });
            },
          ),
        const SizedBox(height: 6),
        Text(
          'A box collection is always saved under GMWF · Dasterkhwaan · Sadqa & Atyaat.',
          style: TextStyle(fontSize: 11.5, color: c.textMuted),
        ),
      ],
    ]);
  }

  /// "Ali Raza · 7 gifts · last PKR 5,000 on 03-12-2026", from the gifts read
  /// once when the window opened.
  String _giftLine(DonorRecord donor) {
    final g = _donorGifts[donor.id];
    if (g == null || g.count == 0) return 'No gifts recorded on this PC yet';
    final last = DateTime.tryParse(g.lastDate);
    final when = last == null ? g.lastDate : DateFormat('dd-MM-yyyy').format(last);
    final amount = g.lastAmount > 0 ? 'PKR ${NumberFormat('#,##0').format(g.lastAmount)}' : 'goods';
    return '${g.count} gift${g.count == 1 ? '' : 's'} · last $amount on $when';
  }

  Widget _buildLinkedDonor() {
    final donor = _selectedDonor!;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: c.success.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.success.withValues(alpha: 0.3)),
      ),
      child: Row(children: [
        Icon(Icons.verified_rounded, color: c.success, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(
              '${donor.name} · registered donor',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: c.textPrimary),
            ),
            Text(
              [if (donor.phones.isNotEmpty) donor.phones.join(', '), _giftLine(donor)].join(' · '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: c.textSecondary),
            ),
          ]),
        ),
        TextButton(onPressed: _showDonorPickerDialog, child: const Text('Change')),
        TextButton(onPressed: _unlinkDonor, child: const Text('Unlink')),
      ]),
    );
  }

  Widget _buildSuggestions({
    required String heading,
    required String action,
    required void Function(DonorRecord) onPick,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.brand.withValues(alpha: 0.3)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(Icons.people_alt_rounded, size: 14, color: c.brand),
          const SizedBox(width: 6),
          Expanded(
            child: Text(heading, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold, color: c.brand)),
          ),
          TextButton(
            onPressed: () => setState(() => _showSuggestions = false),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            child: const Text('Hide'),
          ),
        ]),
        const SizedBox(height: 4),
        for (final donor in _matchingSuggestions)
          InkWell(
            onTap: () => onPick(donor),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              margin: const EdgeInsets.only(bottom: 4),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(8)),
              child: Row(children: [
                CircleAvatar(
                  radius: 13,
                  backgroundColor: c.brand.withValues(alpha: 0.2),
                  child: Text(
                    donor.name.isNotEmpty ? donor.name[0].toUpperCase() : 'D',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: c.brand),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(
                      [donor.name, if (donor.phones.isNotEmpty) donor.phones.first].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: c.textPrimary),
                    ),
                    Text(
                      _giftLine(donor),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: c.textSecondary),
                    ),
                  ]),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(color: c.brand, borderRadius: BorderRadius.circular(6)),
                  child: Text(action, style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: c.onBrand)),
                ),
              ]),
            ),
          ),
      ]),
    );
  }

  // ── Fund ────────────────────────────────────────────────────────────────────

  Widget _buildFundSection(bool isMobile) {
    final purpose = GmwfSelectField<DonationSubtype>(
      label: 'Purpose / Fund Type',
      icon: Icons.label_outline_rounded,
      value: _subtype,
      searchAfter: 12,
      items: const [
        GmwfSelectItem(DonationSubtype.sadqaAtyaat, 'Sadqa & Atyaat'),
        GmwfSelectItem(DonationSubtype.zakat, 'Zakat Eligible'),
        GmwfSelectItem(DonationSubtype.sadqaWajiba, 'Sadqa Wajiba'),
        GmwfSelectItem(DonationSubtype.fitrana, 'Fitrana'),
        GmwfSelectItem(DonationSubtype.fidya, 'Fidya / Kaffarah'),
        GmwfSelectItem(DonationSubtype.iftar, 'Iftar Support'),
        GmwfSelectItem(DonationSubtype.construction, 'Construction'),
        GmwfSelectItem(DonationSubtype.maintenance, 'Maintenance'),
        GmwfSelectItem(DonationSubtype.general, 'General Contribution'),
      ],
      onChanged: (sub) => setState(() => _subtype = sub),
    );
    final department = GmwfSelectField<GmwfSubCategory>(
      label: 'Department / Project',
      icon: Icons.apartment_rounded,
      value: _gmwfSub,
      menuWidth: 320,
      items: const [
        GmwfSelectItem(GmwfSubCategory.dasterkhwaan, 'Dasterkhwaan (Free Food)'),
        GmwfSelectItem(GmwfSubCategory.madrisa, 'Madrassa (Islamic Education)'),
        GmwfSelectItem(GmwfSubCategory.school, 'School (Primary & Secondary)'),
        GmwfSelectItem(GmwfSubCategory.dispensary, 'Dispensary (Medical Relief)'),
        GmwfSelectItem(GmwfSubCategory.libaas, 'Libaas (Clothing Distribution)'),
        GmwfSelectItem(GmwfSubCategory.rashan, 'Food / Rashan Bags'),
        GmwfSelectItem(GmwfSubCategory.general, 'General Welfare & Relief'),
      ],
      onChanged: (sub) => setState(() => _gmwfSub = sub),
    );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      _sectionLabel('Which fund?', Icons.volunteer_activism_rounded),
      _choiceGrid([
        _choice(
          label: 'GMWF Projects',
          icon: Icons.account_tree_rounded,
          selected: _category == DonationCategory.gmwf,
          onTap: () => setState(() {
            _category = DonationCategory.gmwf;
            _gmwfSub = GmwfSubCategory.dasterkhwaan;
          }),
        ),
        _choice(
          label: 'Jamia / Masjid',
          icon: Icons.mosque_rounded,
          selected: _category == DonationCategory.jamia,
          onTap: () => setState(() {
            _category = DonationCategory.jamia;
            _gmwfSub = null;
          }),
        ),
      ], 2),
      const SizedBox(height: 10),
      if (_category == DonationCategory.gmwf) _pair(isMobile, department, purpose) else purpose,
    ]);
  }

  // ── Payment ─────────────────────────────────────────────────────────────────

  Widget _buildPaymentSection(bool isMobile) {
    const methods = <(String, IconData)>[
      ('Cash', Icons.payments_rounded),
      ('Bank Transfer', Icons.account_balance_rounded),
      ('Cheque', Icons.receipt_rounded),
      ('Online', Icons.language_rounded),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      _sectionLabel('How was it paid?', Icons.payment_rounded),
      _choiceGrid([
        for (final (name, icon) in methods)
          _choice(
            label: name,
            icon: icon,
            selected: _paymentMethod == name,
            onTap: () => setState(() => _paymentMethod = name),
          ),
      ], isMobile ? 2 : 4),
    ]);
  }

  // ── More details (paper receipt number, notes) ──────────────────────────────

  Widget _buildMoreDetails(bool isMobile) {
    final filled = _bookReceiptNoCtrl.text.trim().isNotEmpty || _notesCtrl.text.trim().isNotEmpty;
    final open = _moreOpen || filled;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      InkWell(
        onTap: filled ? null : () => setState(() => _moreOpen = !_moreOpen),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18, color: c.brand),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                open ? 'More details' : 'More details · paper receipt number, notes',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.brand),
              ),
            ),
          ]),
        ),
      ),
      if (open) ...[
        const SizedBox(height: 6),
        _pair(
          isMobile,
          TextFormField(
            controller: _bookReceiptNoCtrl,
            focusNode: _bookReceiptNoFocus,
            textInputAction: TextInputAction.next,
            onFieldSubmitted: (_) => FocusScope.of(context).requestFocus(_notesFocus),
            style: TextStyle(color: c.textPrimary, fontSize: 12.5),
            decoration: _dec('Paper receipt number (optional)', hint: 'e.g. R-4820', icon: Icons.receipt_long_rounded),
          ),
          TextFormField(
            controller: _notesCtrl,
            focusNode: _notesFocus,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _submit(),
            style: TextStyle(color: c.textPrimary, fontSize: 12.5),
            decoration: _dec('Remarks / notes (optional)', icon: Icons.notes_rounded),
          ),
        ),
      ],
    ]);
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Footer: what will be saved, Cancel, Save
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildFooter(bool isMobile) {
    final c = context.comfort;
    final amount = double.tryParse(_amountCtrl.text) ?? 0.0;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: isMobile ? 14 : 20, vertical: 12),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border, width: 1))),
      child: Row(children: [
        if (!isMobile)
          Expanded(
            child: Text(
              amount > 0 ? 'PKR ${NumberFormat('#,##0').format(amount)} · $_paymentMethod' : 'Enter the amount to save',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: amount > 0 ? c.textPrimary : c.textMuted),
            ),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        const SizedBox(width: 8),
        Flexible(
          flex: isMobile ? 1 : 0,
          child: FilledButton.icon(
            onPressed: _saving ? null : _submit,
            icon: _saving
                ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                : const Icon(Icons.check_circle_rounded, size: 18),
            label: Text(_saving ? 'Saving...' : 'Save and issue receipt', overflow: TextOverflow.ellipsis),
          ),
        ),
      ]),
    );
  }

  // ───────────────────────────────────────────────────────────────────────────
  // Post-Save Receipt Success & Action View
  // ───────────────────────────────────────────────────────────────────────────

  Widget _buildReceiptSuccessView(RoleThemeData t, bool isMobile) {
    final r = _completedRecord!;
    final receiptNumberDisplay = cleanReceiptNumber(r.receiptNo);
    final amountFormatted = NumberFormat('#,##0').format(r.amount);
    final categoryText = r.categoryId == 'gmwf'
        ? 'GMWF ${(r.gmwfSubCategoryId ?? "").toUpperCase()}'
        : r.categoryId.toUpperCase();
    final subtypeText = (r.subtypeId ?? '').replaceAllMapped(
      RegExp(r'([A-Z])'),
      (m) => ' ${m.group(0)}',
    ).trim();

    return SingleChildScrollView(
      padding: EdgeInsets.all(isMobile ? 16 : 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // ── Celebratory Success Icon ──
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: c.success.withValues(alpha: 0.14),
              border: Border.all(color: c.success, width: 2),
            ),
            child: Center(
              child: Icon(Icons.check_rounded, color: c.success, size: 36),
            ),
          ),
          const SizedBox(height: 14),

          // ── Title ──
          Text(
            'Receipt Issued Successfully!',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              color: c.textPrimary,
              letterSpacing: -0.3,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 4),
          Text(
            'The donation has been recorded securely to the database.',
            style: TextStyle(fontSize: 12, color: c.textSecondary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),

          // ── Receipt Card with Monospace Number & Copy ──
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: c.border, width: 1.2),
            ),
            child: Column(
              children: [
                // Receipt Number Row
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('RECEIPT NUMBER', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: c.textMuted, letterSpacing: 0.5)),
                        const SizedBox(height: 2),
                        Text(
                          receiptNumberDisplay,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 15,
                            fontWeight: FontWeight.w900,
                            color: c.brand,
                          ),
                        ),
                      ],
                    ),
                    IconButton(
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      color: c.brand,
                      tooltip: 'Copy Receipt Number',
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: receiptNumberDisplay));
                        GmwfNotify.done(context, 'Receipt number copied to clipboard!');
                      },
                    ),
                  ],
                ),
                Divider(color: c.border, height: 20),

                // Amount
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Donation Amount', style: TextStyle(fontSize: 12.5, color: c.textSecondary)),
                    Text(
                      'PKR $amountFormatted',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: c.success,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),

                // Donor Name
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Donor', style: TextStyle(fontSize: 12.5, color: c.textSecondary)),
                    Flexible(
                      child: Text(
                        r.donorName,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: c.textPrimary),
                        textAlign: TextAlign.end,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),

                // Cause / Fund
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Fund Category', style: TextStyle(fontSize: 12.5, color: c.textSecondary)),
                    Flexible(
                      child: Text(
                        '$categoryText${subtypeText.isNotEmpty ? " ($subtypeText)" : ""}',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary),
                        textAlign: TextAlign.end,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),

                // Payment Method & Date
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Payment & Date', style: TextStyle(fontSize: 12.5, color: c.textSecondary)),
                    Text(
                      '${r.paymentMethod} • ${r.date}',
                      style: TextStyle(fontSize: 12, color: c.textMuted),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          // ── Quick Receipt Actions (Print, Share, PDF) ──
          Row(
            children: [
              Expanded(
                child: _buildSuccessActionBtn(
                  icon: Icons.print_rounded,
                  label: 'Print',
                  color: c.brand,
                  onTap: () => printReceiptPdf(r, context),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildSuccessActionBtn(
                  icon: FontAwesomeIcons.whatsapp, // WhatsApp logo on WhatsApp buttons (user, 2026-12-03)
                  label: 'Share / WhatsApp',
                  color: c.success,
                  onTap: () => showReceiptShareSheet(context, r.toMap()),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _buildSuccessActionBtn(
                  icon: Icons.picture_as_pdf_rounded,
                  label: 'PDF',
                  color: c.danger,
                  onTap: () => downloadReceiptPdf(r, context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── Navigation Footer ──
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _resetForNewReceipt,
                  icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                  label: const Text('Issue Another Receipt', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.textPrimary,
                    side: BorderSide(color: c.border, width: 1.2),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () => Navigator.pop(context, r),
                  icon: Icon(Icons.done_all_rounded, size: 18, color: c.onBrand),
                  label: Text('Done', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: c.onBrand)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.success,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    elevation: 0,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSuccessActionBtn({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: color,
              ),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// SEARCHABLE DONOR PICKER DIALOG
// ─────────────────────────────────────────────────────────────────────────────

class _DonorPickerDialog extends StatefulWidget {
  final List<DonorRecord> donors;
  final String? currentlySelectedId;

  const _DonorPickerDialog({
    required this.donors,
    this.currentlySelectedId,
  });

  @override
  State<_DonorPickerDialog> createState() => _DonorPickerDialogState();
}

class _DonorPickerDialogState extends State<_DonorPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<DonorRecord> _filtered = [];

  @override
  void initState() {
    super.initState();
    _filtered = widget.donors;
    _searchCtrl.addListener(_onSearchChanged);
  }

  @override
  void dispose() {
    _searchCtrl.removeListener(_onSearchChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    final q = _searchCtrl.text.trim().toLowerCase();
    final cleanQ = q.replaceAll(RegExp(r'\D'), '');

    setState(() {
      if (q.isEmpty) {
        _filtered = widget.donors;
      } else {
        _filtered = widget.donors.where((d) {
          final nameMatch = d.name.toLowerCase().contains(q);
          final idMatch = d.id.toLowerCase().contains(q);
          final cnicMatch = d.cnic != null && d.cnic!.toLowerCase().contains(q);
          final addressMatch = d.address.toLowerCase().contains(q);
          final phoneMatch = cleanQ.isNotEmpty && d.phones.any((p) => p.replaceAll(RegExp(r'\D'), '').contains(cleanQ));
          return nameMatch || idMatch || phoneMatch || cnicMatch || addressMatch;
        }).toList();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    return GmwfDialog(
      icon: Icons.person_search_rounded,
      title: 'Select Registered Donor',
      subtitle: 'Search by donor name, phone number, CNIC, or ID',
      headerActions: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: c.brand.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            '${_filtered.length}',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: c.brand,
            ),
          ),
        ),
      ],
      maxWidth: 540,
      maxHeight: MediaQuery.of(context).size.height * 0.85,
      scrollBody: false,
      bodyPadding: EdgeInsets.zero,
      body: Column(
          mainAxisSize: MainAxisSize.min,
          children: [

            // ── Search Bar ──
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: TextField(
                controller: _searchCtrl,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: 'Search donor name, 0300..., or ID...',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _searchCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.clear_rounded, size: 18),
                          onPressed: () => _searchCtrl.clear(),
                        )
                      : null,
                ),
              ),
            ),

            // ── Donors List ──
            Flexible(
              child: _filtered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(36),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.search_off_rounded, size: 48, color: c.textMuted),
                          const SizedBox(height: 12),
                          Text(
                            'No matching donors found',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: c.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Try searching with a different name or phone number.',
                            style: TextStyle(fontSize: 12, color: c.textSecondary),
                            textAlign: TextAlign.center,
                          ),
                          if (_searchCtrl.text.isNotEmpty) ...[
                            const SizedBox(height: 14),
                            TextButton.icon(
                              onPressed: () => _searchCtrl.clear(),
                              icon: const Icon(Icons.clear_all_rounded, size: 16),
                              label: const Text('Clear Search'),
                            ),
                          ],
                        ],
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      itemCount: _filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 6),
                      itemBuilder: (ctx, idx) {
                        final donor = _filtered[idx];
                        final isSelected = donor.id == widget.currentlySelectedId;
                        final phoneStr = donor.phones.isNotEmpty ? donor.phones.join(', ') : 'No phone';

                        return InkWell(
                          onTap: () => Navigator.pop(context, donor),
                          borderRadius: BorderRadius.circular(12),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? c.brand.withValues(alpha: 0.10)
                                  : c.surfaceSunken,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isSelected ? c.brand : c.border,
                                width: isSelected ? 1.5 : 1.0,
                              ),
                            ),
                            child: Row(
                              children: [
                                CircleAvatar(
                                  radius: 18,
                                  backgroundColor: isSelected ? c.brand : c.brand.withValues(alpha: 0.15),
                                  child: Text(
                                    donor.name.isNotEmpty ? donor.name[0].toUpperCase() : 'D',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.bold,
                                      color: isSelected ? c.onBrand : c.brand,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Flexible(
                                            child: Text(
                                              donor.name,
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.bold,
                                                color: isSelected ? c.brand : c.textPrimary,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          if (donor.phones.isNotEmpty) ...[
                                            const SizedBox(width: 6),
                                            Icon(Icons.verified_rounded, size: 14, color: c.success),
                                          ],
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      Row(
                                        children: [
                                          Icon(Icons.phone_outlined, size: 12, color: c.textSecondary),
                                          const SizedBox(width: 4),
                                          Flexible(
                                            child: Text(
                                              phoneStr,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                                            ),
                                          ),
                                          if (donor.address.isNotEmpty) ...[
                                            const SizedBox(width: 8),
                                            Text('•', style: TextStyle(fontSize: 11, color: c.textMuted)),
                                            const SizedBox(width: 8),
                                            Flexible(
                                              child: Text(
                                                donor.address,
                                                style: TextStyle(fontSize: 11, color: c.textMuted),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                if (isSelected)
                                  Container(
                                    padding: const EdgeInsets.all(4),
                                    decoration: BoxDecoration(
                                      color: c.brand,
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(Icons.check_rounded, size: 14, color: c.onBrand),
                                  )
                                else
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: c.brand.withValues(alpha: 0.08),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      'Select',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                        color: c.brand,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

