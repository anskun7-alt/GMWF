// lib/pages/welfare/ramadan_welfare_screen.dart
//
// Ramadan welfare projects (Rations / Free Libaas): data entry, beneficiary
// vault and the lucky draw.
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// page header (none of its own inside the executive shell) with tabs, slim
// stat strip, the vault as a dense sortable table with a record panel, the
// draw winners as dense rows. Registration, duplicate checks, the draw and
// all texts are unchanged. Colours come from context.comfort only.
// 2026-12-03 (user): every entry belongs to one Ramadan (Hijri year,
// `ramadanYear`, see services/ramadan_year.dart); the header picker filters
// the counts, vault, duplicate check and draw by it. Scan opens a scan box
// (USB scanner / paste) instead of silently reading the clipboard.

import 'dart:async';
import 'dart:io' show File;
import 'package:gmwf/utils/quiet_log.dart';

import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart' show DayFirstDateInputFormatter, GmwfDates;
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf/pages/home/home_module_host.dart';
import 'package:gmwf/pages/office/duty/my_tasks_panel.dart' show MyTasksButton;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../utils/cnic_parser_util.dart';
import '../../utils/formatters.dart';
import '../../services/ramadan_welfare_service.dart';
import '../../services/ramadan_year.dart';
import '../../services/card_photo_reader.dart';
import '../../services/card_bytes_reader.dart';
import '../../services/card_bytes_engine.dart';
import 'card_live_camera.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart' show confirmGmwf;
import 'package:gmwf/widgets/photo_viewer.dart' show GmwfPhotoViewer;
import 'package:intl/intl.dart' show DateFormat;
import '../../services/image_upload_service.dart' show ImageUploadService;
import 'package:gmwf/widgets/gmwf_notify.dart' show GmwfNotify;
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart' show ImagePicker, ImageSource;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'ramadan_bulk_import_page.dart' show openRamadanBulkImport;

part 'ramadan_handover_tab.dart';

class RamadanWelfareScreen extends StatefulWidget {
  final String branchId;
  const RamadanWelfareScreen({
    super.key,
    this.branchId = 'sialkot',
  });

  @override
  State<RamadanWelfareScreen> createState() => _RamadanWelfareScreenState();
}

class _RamadanWelfareScreenState extends State<RamadanWelfareScreen> {
  int _tab = 0;

  // Entry Form State
  String _selectedCampaign = 'rations'; // 'rations', 'libaas'
  final _cnicCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();

  /// The name in Urdu. A person has an English name, an Urdu name, or both
  /// (user, 2026-12-22): at least one of the two is needed.
  final _nameUrduCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final _fatherCtrl = TextEditingController();
  final _dobCtrl = TextEditingController();
  final _cnicFocus = FocusNode();
  final _nameFocus = FocusNode();
  final _phoneFocus = FocusNode();

  /// Camera kept open on the entry page, reading card after card (user,
  /// 2026-12-09). Remembered on this PC.
  late bool _cameraOn = _savedCameraOn();
  int _readAgain = 0; // changes = the camera may give the same card again
  int _savedHere = 0; // entries saved on this screen since it was opened
  bool _fromCard = false; // the form holds what the camera / scanner read
  bool _phoneFromCopy = false; // the phone was read from the copy: ask to confirm
  String _readWarning = ''; // the copy was hard to read / written over (amber note)
  static const _cameraOnKey = 'ramadan_entry_camera_on';
  static bool get _cameraPossible => CardPhotoReader.isAvailable || CardPhotoReader.isPhone;

  static bool _savedCameraOn() {
    try {
      if (_cameraPossible && Hive.isBoxOpen('app_settings')) return Hive.box('app_settings').get(_cameraOnKey) == true;
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_welfare_screen#camera_on_read');
    }
    return false;
  }

  void _setCameraOn(bool on) {
    setState(() => _cameraOn = on);
    try {
      if (Hive.isBoxOpen('app_settings')) Hive.box('app_settings').put(_cameraOnKey, on);
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_welfare_screen#camera_on_save');
    }
  }
  final int _familyMembers = 1;

  /// Ramadan (Hijri year) the whole screen shows and new entries are saved
  /// for. Defaults to the coming / current Ramadan.
  int _year = RamadanYear.current();

  Map<String, dynamic>? _duplicateData;
  bool _isSaving = false;

  // Vault & Filter State
  String _searchQuery = '';
  final _searchCtrl = TextEditingController();
  String _vaultCampaignFilter = 'all';
  Set<String> _hiddenStatus = OfficeErpPickFilter.loadHidden(_statusKey);
  String? _selectedRegId;
  static const _statusKey = 'ramadan_vault_status';

  // Lucky Draw Room State
  String _drawCampaign = 'rations';
  final _winnerCountCtrl = TextEditingController(text: '1000');
  final _libaasChildMaleCtrl = TextEditingController(text: '250');
  final _libaasChildFemaleCtrl = TextEditingController(text: '250');
  final _libaasAdultMaleCtrl = TextEditingController(text: '250');
  final _libaasAdultFemaleCtrl = TextEditingController(text: '250');

  int get _libaasTotalSuits {
    final cm = int.tryParse(_libaasChildMaleCtrl.text.trim()) ?? 0;
    final cf = int.tryParse(_libaasChildFemaleCtrl.text.trim()) ?? 0;
    final am = int.tryParse(_libaasAdultMaleCtrl.text.trim()) ?? 0;
    final af = int.tryParse(_libaasAdultFemaleCtrl.text.trim()) ?? 0;
    return cm + cf + am + af;
  }

  bool _isDrawing = false;
  List<Map<String, dynamic>> _drawWinners = [];
  int _drawWinnersPage = 0;
  bool _showAllWinnersAtOnce = false;

  bool _boxInitialized = false;

  @override
  void initState() {
    super.initState();
    _cnicCtrl.addListener(_onFieldChanged);
    _phoneCtrl.addListener(_onFieldChanged);
    _initStorage();
  }

  Future<void> _initStorage() async {
    await RamadanWelfareService.init();
    if (mounted) setState(() => _boxInitialized = true);
  }

  @override
  void dispose() {
    _cnicCtrl.removeListener(_onFieldChanged);
    _phoneCtrl.removeListener(_onFieldChanged);
    _cnicCtrl.dispose();
    _nameCtrl.dispose();
    _nameUrduCtrl.dispose();
    _phoneCtrl.dispose();
    _notesCtrl.dispose();
    _fatherCtrl.dispose();
    _dobCtrl.dispose();
    _cnicFocus.dispose();
    _nameFocus.dispose();
    _phoneFocus.dispose();
    _searchCtrl.dispose();
    _winnerCountCtrl.dispose();
    _libaasChildMaleCtrl.dispose();
    _libaasChildFemaleCtrl.dispose();
    _libaasAdultMaleCtrl.dispose();
    _libaasAdultFemaleCtrl.dispose();
    super.dispose();
  }

  void _onFieldChanged() {
    final cnicText = _cnicCtrl.text.trim();
    final phoneText = _phoneCtrl.text.trim();
    if (cnicText.length >= 13 || phoneText.length >= 10) {
      final dup = RamadanWelfareService.checkBeneficiaryDuplicate(
        cnic: cnicText,
        phone: phoneText,
        campaign: _selectedCampaign,
        ramadanYear: _year,
      );
      if (mounted) setState(() => _duplicateData = dup);
    } else if (_duplicateData != null) {
      if (mounted) setState(() => _duplicateData = null);
    }
    // The camera panel pauses while a full CNIC is in the form: rebuild only
    // when that changes (not on every key).
    final paused = _cameraPaused;
    if (paused != _shownPaused && mounted) setState(() => _shownPaused = paused);
  }

  bool _shownPaused = false;

  /// A camera read arriving while the form holds another card (typed by hand
  /// while the still was being read) is dropped; "Read again" gets it back.
  void _onCameraRead(CnicParsedResult r) {
    if (_cameraPaused) return;
    _applyRead(r);
  }

  void _showToast(String msg, Color color, {bool floating = false}) {
    AppToast.showSnackBar(
      context,
      SnackBar(
        content: Text(msg),
        backgroundColor: color,
        behavior: floating ? SnackBarBehavior.floating : null,
      ),
    );
  }

  /// Opens the scan box. A USB / 2D scanner types the card code into it like
  /// a keyboard; a code copied from a phone scanner app can be pasted. The
  /// clipboard is NOT read on its own any more: an old CNIC left on it filled
  /// the form with the wrong person.
  Future<void> _openCnicScan() async {
    final parsed = await showDialog<CnicParsedResult>(
      context: context,
      builder: (ctx) => const _CnicScanDialog(),
    );
    if (parsed == null || !mounted) return;
    // Straight into the form (user, 2026-12-09: thousands of cards, no extra
    // "check the details" box each time). The form fields are the check:
    // everything read can be corrected there before Enter saves it.
    _applyRead(parsed);
  }

  /// Puts what was read from a card into the form (any earlier, unsaved
  /// details are replaced) and puts the cursor where typing is needed next.
  void _applyRead(CnicParsedResult r) {
    if (!mounted) return;
    final cnic = CnicParserUtil.normalizeCnic(CnicParserUtil.toAsciiDigits(r.cnic));
    // English and Urdu each go to their own box; a card that gave only an
    // Urdu name fills only the Urdu box.
    var name = r.name.trim();
    var urdu = r.nameUrdu.trim();
    if (CnicParserUtil.hasUrdu(name)) {
      if (urdu.isEmpty) urdu = name;
      name = '';
    }
    setState(() {
      _cnicCtrl.text = cnic.length == 13 ? CnicParserUtil.formatCnic(cnic) : r.cnic;
      _nameCtrl.text = name.toUpperCase();
      _nameUrduCtrl.text = urdu;
      _fatherCtrl.text = r.fatherName.trim();
      _dobCtrl.text = RegExp(r'^\d{2}-\d{2}-\d{4}$').hasMatch(r.dob.trim()) ? r.dob.trim() : '';
      // A number written on the copy (sometimes by hand) is filled in but
      // marked: the person confirms it before Enter.
      // The camera picks the number seen most often over its stills; a
      // scanner / photo read looks in the text itself.
      final mobile = r.phone.isNotEmpty
          ? MobileRead(phone: r.phone, problem: r.phoneProblem)
          : CnicParserUtil.readMobile(r.rawText);
      _phoneCtrl.text = mobile.phone;
      _phoneFromCopy = mobile.phone.isNotEmpty;
      _readWarning = switch (mobile.problem) {
        MobileProblem.none => '',
        MobileProblem.doubtful =>
          'The phone on the copy was hard to read: some digits were guessed. Read it back to the person before Enter.',
        MobileProblem.overlap =>
          'The phone is written over the card details. Check the name and date of birth against the card as well.',
        MobileProblem.unclear =>
          'A number starting with 03 is written on the copy but could not be read clearly. Ask the person and type it.',
        MobileProblem.several =>
          'More than one number is written on the copy. Ask the person which one is theirs and type it.',
      };
      // Two reads of this card gave different numbers: one digit is wrong
      // somewhere, and only a person looking at the card can tell which.
      if (r.cnicDoubt.isNotEmpty) {
        final more = _readWarning.isEmpty ? '' : '\n$_readWarning';
        _readWarning = 'The CNIC was hard to read: it was also read as ${r.cnicDoubt}. '
            "Compare the number, the name and the father's name with the card before Enter.$more";
      }
      // The Urdu name is the app's own reading of the card's script: right
      // most of the time, never certain.
      if (urdu.isNotEmpty) {
        final more = _readWarning.isEmpty ? '' : '\n$_readWarning';
        _readWarning = 'The Urdu name was read from the card by the app. Compare it with the card.$more';
      }
      _notesCtrl.clear();
      _fromCard = true;
    });
    _onFieldChanged();
    if (_duplicateData != null) return; // banner says it; the next card can come
    if (_nameCtrl.text.isEmpty && _nameUrduCtrl.text.isEmpty) {
      _nameFocus.requestFocus();
    } else {
      _phoneFocus.requestFocus();
      // A phone read from the copy is selected: typing the right one replaces it.
      if (_phoneFromCopy) {
        _phoneCtrl.selection = TextSelection(baseOffset: 0, extentOffset: _phoneCtrl.text.length);
      }
    }
  }

  /// Empties the form (Esc): skip this card and go on with the next one.
  void _clearEntry() {
    setState(() {
      for (final c in [_cnicCtrl, _nameCtrl, _nameUrduCtrl, _phoneCtrl, _notesCtrl, _fatherCtrl, _dobCtrl]) {
        c.clear();
      }
      _duplicateData = null;
      _fromCard = false;
      _phoneFromCopy = false;
      _readWarning = '';
      _readAgain++; // the camera may read the same card again
    });
    _cnicFocus.requestFocus();
  }

  /// The camera waits while the form holds a card that can still be saved.
  bool get _cameraPaused =>
      CnicParserUtil.normalizeCnic(_cnicCtrl.text).length == 13 && _duplicateData == null && !_isSaving;

  Future<void> _submitRegistration() async {
    if (_isSaving) return;
    final cnic = _cnicCtrl.text.trim();
    // English box and Urdu box; Urdu typed into the English box counts as Urdu.
    var english = _nameCtrl.text.trim();
    var urduName = _nameUrduCtrl.text.trim();
    if (CnicParserUtil.hasUrdu(english)) {
      if (urduName.isEmpty) urduName = english;
      english = '';
    }
    // Stored as before: `name` is the English name, or the Urdu one when there
    // is no English; `nameUrdu` only when the person has both.
    final name = english.isNotEmpty ? english : urduName;
    final phone = _phoneCtrl.text.trim();
    final father = _fatherCtrl.text.trim();
    final dob = _dobCtrl.text.trim();

    if (cnic.length < 13) {
      _showError('Please enter a valid 13-digit CNIC number.');
      _cnicFocus.requestFocus();
      return;
    }
    if (name.isEmpty) {
      _showError('Type the name in English or in Urdu. At least one is needed.');
      _nameFocus.requestFocus();
      return;
    }
    final phoneDigits = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (phoneDigits.length != 11) {
      _showError('Please enter a valid 11-digit mobile phone number (e.g. 03001234567).');
      _phoneFocus.requestFocus();
      return;
    }
    if (dob.isNotEmpty && GmwfDates.parse(dob) == null) {
      _showError('Date of birth must be dd-mm-yyyy, or left empty.');
      return;
    }

    // Double check duplicate for CNIC or Phone Number
    final dup = RamadanWelfareService.checkBeneficiaryDuplicate(
      cnic: cnic,
      phone: phone,
      campaign: _selectedCampaign,
      ramadanYear: _year,
    );
    if (dup != null) {
      setState(() => _duplicateData = dup);
      _showError('Duplicate Entry! ${dup['dupReason'] ?? 'This record'} is already registered in this campaign for ${RamadanYear.label(_year)}.');
      return;
    }

    setState(() => _isSaving = true);
    try {
      final opName = _operatorName();

      final res = await RamadanWelfareService.registerBeneficiary(
        cnic: cnic,
        name: name,
        phone: phone,
        campaign: _selectedCampaign,
        branchId: widget.branchId,
        operatorName: opName,
        familyMembers: _familyMembers,
        notes: _notesCtrl.text,
        ramadanYear: _year,
        // Father / birth date are form fields now (seen and corrected there);
        // the Urdu name read from a card only while the CNIC is the read one.
        fatherName: father,
        nameUrdu: english.isNotEmpty ? urduName : '',
        dateOfBirth: dob,
      );

      if (mounted) {
        setState(() {
          _isSaving = false;
          for (final c in [_cnicCtrl, _nameCtrl, _nameUrduCtrl, _phoneCtrl, _notesCtrl, _fatherCtrl, _dobCtrl]) {
            c.clear();
          }
          _duplicateData = null;
                  _fromCard = false;
          _phoneFromCopy = false;
          _readWarning = '';
          _savedHere++;
        });

        _showToast(
            'Saved: $name · Serial ${res['serialNo']}',
            context.comfort.success,
            floating: true);
        // Ready for the next card: the camera reads it by itself, else type /
        // scan the next CNIC.
        _cnicFocus.requestFocus();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSaving = false);
        _showError('Failed to register beneficiary: $e');
      }
    }
  }

  void _showError(String msg) => _showToast(msg, context.comfort.danger, floating: true);

  static String _operatorName() {
    try {
      final u = FirebaseAuth.instance.currentUser;
      return u?.displayName ?? u?.email?.split('@').first ?? 'Office Staff';
    } catch (e, st) {
      // Sign-in service not started (offline start): the save must still work.
      logQuiet(e, st, 'ramadan_welfare_screen#operator');
      return 'Office Staff';
    }
  }

  Future<void> _runLuckyDraw() async {
    final count = _drawCampaign == 'libaas'
        ? _libaasTotalSuits
        : (int.tryParse(_winnerCountCtrl.text.trim()) ?? 1000);
    if (count <= 0) {
      _showError('Please enter a valid winner count (> 0).');
      return;
    }

    final eligible = RamadanWelfareService.getRegistrations(
      campaign: _drawCampaign,
      branchId: widget.branchId,
      ramadanYear: _year,
    ).where((r) => r['isWinner'] != true).toList();

    if (eligible.isEmpty) {
      _showError('No eligible non-winner applicants found for campaign: ${_drawCampaign.toUpperCase()} in ${RamadanYear.label(_year)}');
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return _RamadanDialog(
          icon: Icons.casino_rounded,
          tone: c.brand,
          title: 'Confirm Lucky Draw',
          body: Text(
            'Run automated lucky draw for campaign [${_drawCampaign.toUpperCase()}], ${RamadanYear.label(_year)}?\n\n'
            '• Total Eligible Pool: ${eligible.length} applicants\n'
            '• Winners to Pick: $count\n\n'
            'This action is provably fair and will generate official winning passes.',
            style: GText.body2(c.textSecondary).copyWith(height: 1.5),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Start Lucky Draw'),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    setState(() => _isDrawing = true);
    await Future.delayed(const Duration(milliseconds: 1500)); // Animated delay

    final winners = await RamadanWelfareService.executeLuckyDraw(
      campaign: _drawCampaign,
      winnerCount: count,
      branchId: widget.branchId,
      ramadanYear: _year,
    );

    if (mounted) {
      setState(() {
        _isDrawing = false;
        _drawWinners = winners;
      });

      _showToast('🎉 Lucky Draw Complete! Picked ${winners.length} Winners!', context.comfort.info, floating: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    if (!_boxInitialized || !Hive.isBoxOpen(RamadanWelfareService.boxName)) {
      return Scaffold(
        backgroundColor: c.background,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: c.brand),
              const SizedBox(height: Gsp.sp4),
              Text('Initializing Ramadan Storage...', style: GText.body2(c.textSecondary)),
            ],
          ),
        ),
      );
    }

    return ValueListenableBuilder<Box>(
      valueListenable: DebouncedBoxListenable.shared(Hive.box(RamadanWelfareService.boxName)),
      builder: (context, box, _) {
        final everyYear = RamadanWelfareService.getRegistrations(branchId: widget.branchId);
        final years = RamadanYear.pickerYears(everyYear);
        final allRegs = [
          for (final r in everyYear)
            if (RamadanYear.ofEntry(r) == _year) r,
        ];
        final rationsCount = allRegs.where((r) => r['campaign'] == 'rations' || r['campaign'] == 'both').length;
        final libaasCount = allRegs.where((r) => r['campaign'] == 'libaas' || r['campaign'] == 'both').length;
        final totalWinners = allRegs.where((r) => r['isWinner'] == true).length;
        final totalGiven = allRegs.where(RamadanWelfareService.isGiven).length;
        final hosted = HomeModuleHost.isModuleRoot(context);

        final Widget body;
        switch (_tab) {
          case 1:
            body = _buildBeneficiaryVaultTab(allRegs);
          case 2:
            body = _buildLuckyDrawTab(allRegs);
          case 3:
            body = _HandoverTab(
              key: ValueKey('handover_$_year'),
              branchId: widget.branchId,
              year: _year,
              givenHere: totalGiven,
            );
          default:
            body = _buildDataEntryTab();
        }

        return Scaffold(
          backgroundColor: c.background,
          body: SafeArea(
            child: OfficeErpPage(
              title: 'GMWF Ramadan Projects',
              subtitle: 'Hybrid office',
              icon: GIcons.ramadan,
              breadcrumbs: const ['Welfare'],
              filters: [
                OfficeErpFilter<int>(
                  label: 'Ramadan',
                  value: _year,
                  width: 200,
                  options: {for (final y in years) y: RamadanYear.label(y)},
                  onChanged: (y) => setState(() {
                    _year = y;
                    _selectedRegId = null;
                    _drawWinners = [];
                    _drawWinnersPage = 0;
                    _onFieldChanged();
                  }),
                ),
              ],
              onBack: !hosted && Navigator.of(context).canPop() ? () => Navigator.maybePop(context) : null,
              actions: [
                // Standalone welfare login: My tasks here (the shell has its own Tasks).
                if (!hosted) const MyTasksButton(),
              ],
              tabs: OfficeErpTabs(
                labels: const ['Hybrid Data Entry', 'Beneficiary Vault', '1,000 Lucky Draw', 'Hand over'],
                icons: const [
                  Icons.app_registration_rounded,
                  Icons.badge_rounded,
                  Icons.casino_rounded,
                  Icons.volunteer_activism_rounded,
                ],
                counts: [null, allRegs.length, null, totalGiven],
                selected: _tab,
                onChanged: (i) => setState(() => _tab = i),
              ),
              stats: OfficeErpStatStrip([
                OfficeErpStat(label: 'Rations', value: '$rationsCount', icon: GIcons.groceries, color: c.success),
                OfficeErpStat(label: 'Libaas', value: '$libaasCount', icon: GIcons.clothes, color: c.info),
                OfficeErpStat(label: 'Winners', value: '$totalWinners', icon: Icons.emoji_events_rounded, color: c.warning),
                OfficeErpStat(
                    label: 'Given (this PC)', value: '$totalGiven', icon: Icons.volunteer_activism_rounded, color: c.brand),
              ]),
              child: body,
            ),
          ),
        );
      },
    );
  }

  // ── Tab 1: Hybrid Data Entry ──

  Widget _buildDataEntryTab() {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f2): _openCnicScan,
        const SingleActivator(LogicalKeyboardKey.escape): _clearEntry,
      },
      child: _dataEntryBody(),
    );
  }

  /// The camera panel kept open beside (wide screens) or above the form.
  Widget _cameraCard() {
    final c = context.comfort;
    return OfficeErpCard(
      expand: false,
      title: 'Camera: reads card after card',
      subtitle: 'Front of the card or a copy, any way round. Saved here: $_savedHere',
      actions: [
        TextButton.icon(
          onPressed: () => setState(() => _readAgain++),
          icon: const Icon(Icons.refresh_rounded, size: 16),
          label: const Text('Read again'),
        ),
        TextButton.icon(
          onPressed: () => _setCameraOn(false),
          icon: const Icon(Icons.videocam_off_rounded, size: 16),
          label: const Text('Turn off'),
        ),
      ],
      padding: const EdgeInsets.all(Gsp.sp3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          cardLiveCameraPanel(
            onRead: _onCameraRead,
            paused: _cameraPaused,
            readAgainToken: _readAgain,
          ),
          const SizedBox(height: Gsp.sp2),
          Text(
            'Card read → the form fills → type what is missing (phone) → Enter saves → next card. '
            'Esc skips a card.',
            style: GText.caption(c.textMuted),
          ),
        ],
      ),
    );
  }

  Widget _dataEntryBody() {
    return LayoutBuilder(builder: (context, box) {
      final camera = _cameraOn && _cameraPossible;
      final side = camera && box.maxWidth >= 1100;
      final form = _entryColumn(showCameraAbove: camera && !side);
      return SingleChildScrollView(
        child: Align(
          alignment: AlignmentDirectional.topStart,
          child: side
              ? ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1260),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: form),
                      const SizedBox(width: Gsp.sp3),
                      SizedBox(width: 460, child: _cameraCard()),
                    ],
                  ),
                )
              : ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: form),
        ),
      );
    });
  }

  Widget _entryColumn({required bool showCameraAbove}) {
    final c = context.comfort;
    return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showCameraAbove) ...[
                _cameraCard(),
                const SizedBox(height: Gsp.sp3),
              ],
              // Campaign Selector
              OfficeErpCard(
                expand: false,
                title: 'Select Ramadan welfare project',
                padding: const EdgeInsets.all(Gsp.sp3),
                child: Row(
                  children: [
                    Expanded(child: _campaignChip('rations', 'GMWF Rations', GIcons.groceries)),
                    const SizedBox(width: Gsp.sp3),
                    Expanded(child: _campaignChip('libaas', 'GMWF Free Libaas', GIcons.clothes)),
                  ],
                ),
              ),

              const SizedBox(height: Gsp.sp3),

              // Duplicate Alert Banner
              if (_duplicateData != null)
                Container(
                  margin: const EdgeInsets.only(bottom: Gsp.sp3),
                  padding: const EdgeInsets.all(Gsp.sp3),
                  decoration: BoxDecoration(
                    color: c.dangerBg,
                    borderRadius: OfficeErp.radius,
                    border: Border.all(color: c.danger.withValues(alpha: 0.5)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(GIcons.warning, color: c.danger, size: 24),
                      const SizedBox(width: Gsp.sp3),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('DUPLICATE ENTRY DETECTED', style: GText.body2Bold(c.danger)),
                            const SizedBox(height: 2),
                            Text(
                              'CNIC ${_duplicateData!['cnic']} was ALREADY registered for '
                              '[${(_duplicateData!['campaign'] ?? '').toString().toUpperCase()}] '
                              'in ${RamadanYear.label(_year)} '
                              'on ${_duplicateData!['registeredAt']?.toString().split('T').first ?? 'N/A'} '
                              'by Staff: ${_duplicateData!['operatorName'] ?? 'Unknown'}. '
                              'Press Esc (or show the next card) to go on.',
                              style: GText.caption(c.textPrimary),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

              // Main Entry Card
              OfficeErpCard(
                expand: false,
                title: 'Beneficiary Identity & Contact',
                subtitle: _year == RamadanYear.current()
                    ? 'Saved for ${RamadanYear.label(_year)}'
                    : 'Saved for ${RamadanYear.label(_year)} — not the current Ramadan (${RamadanYear.label(RamadanYear.current())})',
                actions: [
                  if (_cameraPossible && !_cameraOn)
                    OutlinedButton.icon(
                      onPressed: () => _setCameraOn(true),
                      icon: const Icon(Icons.videocam_rounded, size: 16),
                      label: const Text('Keep camera on'),
                    ),
                  Tooltip(
                    message: 'Scan the code on the back of the card, a photo, or paste it (F2)',
                    child: OutlinedButton.icon(
                      onPressed: _openCnicScan,
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
                      label: const Text('Scan (F2)'),
                    ),
                  ),
                  if (!kIsWeb)
                    Tooltip(
                      message: 'Many card photos or a folder of scans at once, for Rations, Libaas or both',
                      child: OutlinedButton.icon(
                        onPressed: () => openRamadanBulkImport(
                          context,
                          campaign: _selectedCampaign,
                          ramadanYear: _year,
                          branchId: widget.branchId,
                          operatorName: _operatorName(),
                        ).then((_) {
                          if (mounted) setState(() {});
                        }),
                        icon: const Icon(Icons.photo_library_rounded, size: 16),
                        label: const Text('Bulk photos'),
                      ),
                    ),
                ],
                padding: const EdgeInsets.all(Gsp.sp4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_fromCard && _cnicCtrl.text.isNotEmpty) ...[
                      Row(children: [
                        Icon(GIcons.checkCircle, size: 16, color: c.success),
                        const SizedBox(width: Gsp.sp2),
                        Expanded(
                          child: Text(
                            _nameCtrl.text.isEmpty && _nameUrduCtrl.text.isEmpty
                                ? 'Read from the card. The name could not be read (Urdu only, or written over): type it in English or Urdu, then the phone, then Enter.'
                                : _phoneFromCopy
                                    ? 'Read from the card and the copy. Confirm the phone with the person, then Enter.'
                                    : 'Read from the card. Compare with the card, type the phone, then Enter.',
                            style: GText.caption(c.success),
                          ),
                        ),
                      ]),
                      if (_readWarning.isNotEmpty) ...[
                        const SizedBox(height: Gsp.sp2),
                        Container(
                          padding: const EdgeInsets.all(Gsp.sp2),
                          decoration: BoxDecoration(
                            color: c.warning.withValues(alpha: 0.10),
                            borderRadius: OfficeErp.radius,
                            border: Border.all(color: c.warning.withValues(alpha: 0.6)),
                          ),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Icon(GIcons.warning, size: 18, color: c.warning),
                            const SizedBox(width: Gsp.sp2),
                            Expanded(child: Text(_readWarning, style: GText.body2Bold(c.warning))),
                          ]),
                        ),
                      ],
                      const SizedBox(height: Gsp.sp3),
                    ],
                    // CNIC Field (Enter → name)
                    TextField(
                      controller: _cnicCtrl,
                      focusNode: _cnicFocus,
                      autofocus: !CardPhotoReader.isPhone,
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => _nameFocus.requestFocus(),
                      inputFormatters: [const _AsciiDigitsFormatter(), CNICInputFormatter(), LengthLimitingTextInputFormatter(15)],
                      style: GText.body1Bold(c.textPrimary),
                      decoration: const InputDecoration(
                        labelText: 'CNIC / Identity Number *',
                        hintText: '34101-1234567-1',
                        prefixIcon: Icon(Icons.badge_rounded, size: 18),
                      ),
                    ),
                    const SizedBox(height: Gsp.sp3),

                    // Full Name Field (Enter → phone)
                    // English or Urdu; the field turns right-to-left for Urdu.
                    _AutoDirField(
                      controller: _nameCtrl,
                      focusNode: _nameFocus,
                      style: GText.body1(c.textPrimary),
                      upperCase: true,
                      label: 'Name in English',
                      hint: 'e.g. MUHAMMAD ZEESHAN',
                      icon: GIcons.profile,
                      onSubmitted: () => _phoneFocus.requestFocus(),
                    ),
                    const SizedBox(height: Gsp.sp2),
                    _AutoDirField(
                      controller: _nameUrduCtrl,
                      style: GText.body1(c.textPrimary),
                      label: 'Name in Urdu  ·  اردو نام',
                      hint: 'محمد ذیشان',
                      icon: GIcons.profile,
                      onSubmitted: () => _phoneFocus.requestFocus(),
                    ),
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: Gsp.sp1, top: 4),
                      child: Text(
                        'Fill the name the card shows: English, Urdu, or both. At least one is needed. '
                        'The app tries to read the Urdu name from a card photo: always compare it with the card.',
                        style: GText.caption(c.textMuted),
                      ),
                    ),
                    const SizedBox(height: Gsp.sp3),

                    // Phone Number Field (Max 11 digits; Enter saves)
                    TextField(
                      controller: _phoneCtrl,
                      focusNode: _phoneFocus,
                      keyboardType: TextInputType.phone,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) {
                        if (_duplicateData == null) _submitRegistration();
                      },
                      // Typed by the operator: no longer "read from the copy".
                      onChanged: (_) {
                        if (_phoneFromCopy) setState(() => _phoneFromCopy = false);
                      },
                      inputFormatters: [const _AsciiDigitsFormatter(), FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
                      style: GText.body1Bold(_phoneFromCopy ? c.warning : c.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Mobile Phone Number * (11 Digits)',
                        hintText: 'e.g. 03001234567',
                        prefixIcon: const Icon(GIcons.phone, size: 18),
                        helperText: _phoneFromCopy
                            ? 'Read from the number written on the copy: ask the person, then Enter (or type the right one)'
                            : 'Enter saves the entry',
                        helperStyle: _phoneFromCopy ? GText.caption(c.warning) : null,
                        helperMaxLines: 2,
                      ),
                    ),
                    const SizedBox(height: Gsp.sp3),

                    // From the card when readable; optional (Tab to reach).
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 3,
                          child: _AutoDirField(
                            controller: _fatherCtrl,
                            label: 'Father / husband name (optional)',
                            icon: GIcons.users,
                            onSubmitted: () {
                              if (_duplicateData == null) _submitRegistration();
                            },
                          ),
                        ),
                        const SizedBox(width: Gsp.sp3),
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: _dobCtrl,
                            keyboardType: TextInputType.number,
                            inputFormatters: [const _AsciiDigitsFormatter(), const DayFirstDateInputFormatter()],
                            onSubmitted: (_) {
                              if (_duplicateData == null) _submitRegistration();
                            },
                            decoration: const InputDecoration(
                              labelText: 'Date of birth (optional)',
                              hintText: 'dd-mm-yyyy',
                              prefixIcon: Icon(GIcons.calendar, size: 18),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: Gsp.sp4),

                    Row(children: [
                      SizedBox(
                        height: 44,
                        child: OutlinedButton.icon(
                          onPressed: _isSaving ? null : _clearEntry,
                          icon: const Icon(GIcons.close, size: 18),
                          label: const Text('Clear (Esc)'),
                        ),
                      ),
                      const SizedBox(width: Gsp.sp3),
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: FilledButton.icon(
                            onPressed: (_isSaving || _duplicateData != null) ? null : _submitRegistration,
                            icon: _isSaving
                                ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2))
                                : const Icon(Icons.how_to_reg_rounded, size: 18),
                            label: Text(_isSaving ? 'SAVING…' : 'SAVE ENTRY (Enter)'),
                          ),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
            ],
          );
  }

  Widget _campaignChip(String id, String label, IconData icon) {
    final c = context.comfort;
    final isSelected = _selectedCampaign == id;
    return InkWell(
      onTap: () => setState(() {
        _selectedCampaign = id;
        _onFieldChanged();
      }),
      borderRadius: OfficeErp.radius,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: Gsp.sp3, horizontal: Gsp.sp2),
        decoration: BoxDecoration(
          color: isSelected ? c.brandSoft : c.surface,
          borderRadius: OfficeErp.radius,
          border: Border.all(color: isSelected ? c.brand : c.border, width: isSelected ? 1.5 : 1),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 18, color: isSelected ? c.brand : c.textSecondary),
            const SizedBox(width: Gsp.sp2),
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: GText.body2Bold(isSelected ? c.brand : c.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Tab 2: Beneficiary Vault ──

  Widget _campaignBadge(String campaign) {
    final c = context.comfort;
    final upper = campaign.toUpperCase();
    return OfficeErpChip(upper.isEmpty ? '—' : upper, color: upper == 'RATIONS' ? c.success : c.info);
  }

  Widget _buildBeneficiaryVaultTab(List<Map<String, dynamic>> allRegs) {
    final c = context.comfort;
    final wide = OfficeErp.wide(context);
    final filtered = RamadanWelfareService.getRegistrations(
      branchId: widget.branchId,
      campaign: _vaultCampaignFilter,
      searchQuery: _searchQuery,
      ramadanYear: _year,
    );

    var winners = 0;
    for (final r in filtered) {
      if (r['isWinner'] == true) winners++;
    }
    final shown = [
      for (final r in filtered)
        if (!_hiddenStatus.contains(r['isWinner'] == true ? 'winner' : 'registered')) r,
    ];

    String keyOf(Map<String, dynamic> r) => (r['id'] ?? r['serialNo'] ?? r['cnic'] ?? '').toString();

    Map<String, dynamic>? selected;
    if (_selectedRegId != null) {
      for (final r in shown) {
        if (keyOf(r) == _selectedRegId) {
          selected = r;
          break;
        }
      }
    }

    return OfficeErpMasterDetail(
      master: OfficeErpCard(
        toolbar: OfficeErpToolbar(
          search: _searchCtrl,
          searchHint: 'Search by CNIC, Name, Phone, or Serial #...',
          onSearch: (val) => setState(() => _searchQuery = val),
          filters: [
            OfficeErpFilter<String>(
              label: 'Campaign',
              value: _vaultCampaignFilter,
              width: 210,
              options: {
                'all': 'All Campaigns (${allRegs.length})',
                'rations': 'Rations',
                'libaas': 'Libaas',
                'both': 'Both (Combo)',
              },
              onChanged: (v) => setState(() {
                _vaultCampaignFilter = v;
                _selectedRegId = null;
              }),
            ),
            OfficeErpPickFilter(
              label: 'Status',
              storageKey: _statusKey,
              options: const {'registered': 'Registered', 'winner': 'Winner'},
              counts: {'registered': filtered.length - winners, 'winner': winners},
              hidden: _hiddenStatus,
              onChanged: (v) => setState(() {
                _hiddenStatus = v;
                _selectedRegId = null;
              }),
            ),
          ],
        ),
        child: OfficeErpTable<Map<String, dynamic>>(
          rows: shown,
          rowKey: keyOf,
          selectedKey: selected == null ? null : keyOf(selected),
          minWidth: 760,
          pageSizes: const [50, 100, 200],
          empty: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(GIcons.inbox, size: 40, color: c.textMuted),
                const SizedBox(height: Gsp.sp3),
                Text('No beneficiaries found matching query', style: GText.body2(c.textSecondary)),
              ],
            ),
          ),
          onRowTap: (r) {
            if (wide) {
              setState(() => _selectedRegId = keyOf(r) == _selectedRegId ? null : keyOf(r));
            } else {
              OfficeErp.showDetail(context, (sheetCtx) => _vaultPanel(r, onClose: () => Navigator.pop(sheetCtx)));
            }
          },
          columns: [
            OfficeErpColumn(
              label: 'Serial',
              width: 130,
              sortValue: (r) => (r['serialNo'] ?? '').toString(),
              cell: (r) => OfficeErpCell.mono(context, (r['serialNo'] ?? 'N/A').toString()),
            ),
            OfficeErpColumn(
              label: 'Name',
              flex: 4,
              sortValue: (r) => (r['name'] ?? '').toString().toLowerCase(),
              cell: (r) => OfficeErpCell.primary(
                context,
                (r['name'] ?? 'N/A').toString(),
                leading: r['isWinner'] == true ? Icon(Icons.emoji_events_rounded, size: 18, color: c.warning) : null,
              ),
            ),
            OfficeErpColumn(
              label: 'CNIC',
              flex: 3,
              sortValue: (r) => (r['cnic'] ?? '').toString(),
              cell: (r) => OfficeErpCell.mono(context, (r['cnic'] ?? '').toString()),
            ),
            OfficeErpColumn(
              label: 'Phone',
              flex: 3,
              hideBelow: 820,
              sortValue: (r) => (r['phone'] ?? '').toString(),
              cell: (r) => OfficeErpCell.text(context, (r['phone'] ?? '').toString()),
            ),
            OfficeErpColumn(
              label: 'Campaign',
              width: 110,
              sortValue: (r) => (r['campaign'] ?? '').toString(),
              cell: (r) => _campaignBadge((r['campaign'] ?? '').toString()),
            ),
            OfficeErpColumn(
              label: 'Registered / Pass',
              flex: 3,
              sortValue: (r) => r['isWinner'] == true
                  ? 'z${r['winPassNo'] ?? ''}'
                  : (r['registeredAt'] ?? '').toString(),
              cell: (r) => r['isWinner'] == true
                  ? OfficeErpChip((r['winPassNo'] ?? 'WINNER').toString(), color: c.warning)
                  : OfficeErpCell.text(context, r['registeredAt']?.toString().split('T').first ?? '', muted: true),
            ),
          ],
        ),
      ),
      detail: (wide && selected != null) ? _vaultPanel(selected, onClose: () => setState(() => _selectedRegId = null)) : null,
    );
  }

  /// Record panel for one registration. The old card had no actions, so the
  /// panel has none either: it shows the full record.
  Widget _vaultPanel(Map<String, dynamic> r, {VoidCallback? onClose}) {
    final c = context.comfort;
    final isWinner = r['isWinner'] == true;
    String s(String k) => (r[k] ?? '').toString();
    return OfficeErpDetailPanel(
      title: (r['name'] ?? 'N/A').toString(),
      subtitle: 'Serial: ${r['serialNo'] ?? 'N/A'}',
      onClose: onClose,
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: isWinner ? c.warningBg : c.brandSoft,
        child: Icon(isWinner ? Icons.emoji_events_rounded : GIcons.profile, size: 18, color: isWinner ? c.warning : c.brand),
      ),
      chips: [
        _campaignBadge(s('campaign')),
        if (isWinner) OfficeErpChip((r['winPassNo'] ?? 'WINNER').toString(), color: c.warning),
      ],
      children: [
        OfficeErpFacts(title: 'Beneficiary', facts: [
          ('Name', s('name')),
          if (s('nameUrdu').isNotEmpty) ('Name (Urdu)', s('nameUrdu')),
          ('CNIC', s('cnic')),
          if (s('fatherName').isNotEmpty) ('Father / husband', s('fatherName')),
          if (s('dateOfBirth').isNotEmpty) ('Date of birth', s('dateOfBirth')),
          ('Phone', s('phone')),
          ('Campaign', s('campaign').toUpperCase()),
          if (s('familyMembers').isNotEmpty) ('Family members', s('familyMembers')),
          if (s('notes').isNotEmpty) ('Notes', s('notes')),
        ]),
        OfficeErpFacts(title: 'Record', facts: [
          ('Serial', s('serialNo')),
          ('Ramadan', RamadanYear.label(RamadanYear.ofEntry(r))),
          ('Registered', s('registeredAt').split('T').first),
          ('Registered by', s('operatorName')),
          ('Winner', isWinner ? 'Yes' : 'No'),
          if (isWinner) ('Win pass', s('winPassNo')),
        ]),
      ],
    );
  }

  // ── Tab 3: 1,000 Winner Lucky Draw Room ──

  Widget _buildLuckyDrawTab(List<Map<String, dynamic>> allRegs) {
    final c = context.comfort;
    final eligible = RamadanWelfareService.getRegistrations(
      campaign: _drawCampaign,
      branchId: widget.branchId,
      ramadanYear: _year,
    ).where((r) => r['isWinner'] != true).toList();

    Widget numberField(TextEditingController ctrl, String label, String hint) => TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          style: GText.body2Bold(c.textPrimary),
          decoration: InputDecoration(labelText: label, hintText: hint),
          onChanged: (_) => setState(() {}),
        );

    return SingleChildScrollView(
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Lucky draw summary
              OfficeErpCard(
                expand: false,
                title: 'Ramadan 1,000 winner lucky draw',
                subtitle: 'Provably fair automated random winner selection algorithm for GMWF Ramadan welfare campaigns.',
                padding: const EdgeInsets.all(Gsp.sp3),
                child: OfficeErpStatStrip([
                  OfficeErpStat(label: 'ELIGIBLE APPLICANTS', value: '${eligible.length}', icon: GIcons.users),
                  OfficeErpStat(label: 'CAMPAIGN', value: _drawCampaign.toUpperCase(), icon: Icons.label_rounded, color: c.info),
                  OfficeErpStat(label: 'RAMADAN', value: '$_year', caption: '${RamadanYear.gregorianYearOf(_year)}', icon: GIcons.ramadan),
                ]),
              ),

              const SizedBox(height: Gsp.sp3),

              // Controls Card
              OfficeErpCard(
                expand: false,
                title: 'Lucky draw configuration',
                padding: const EdgeInsets.all(Gsp.sp4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GmwfSelect<String>(
                      label: 'Target Campaign',
                      value: _drawCampaign,
                      expand: true,
                      height: 44,
                      items: const [
                        GmwfSelectItem('rations', '🍚 GMWF Rations'),
                        GmwfSelectItem('libaas', '👗 GMWF Free Libaas'),
                      ],
                      onChanged: (val) => setState(() => _drawCampaign = val),
                    ),
                    const SizedBox(height: Gsp.sp3),

                    if (_drawCampaign == 'rations') ...[
                      numberField(_winnerCountCtrl, 'Ration Winners Count (Total Packages)', '1000'),
                    ] else ...[
                      Text('Free Libaas Suit Allocation (Child Male / Child Female / Adult)', style: GText.body2Bold(c.textPrimary)),
                      const SizedBox(height: Gsp.sp3),
                      Row(
                        children: [
                          Expanded(child: numberField(_libaasChildMaleCtrl, '👦 Child Male Suits', '250')),
                          const SizedBox(width: Gsp.sp3),
                          Expanded(child: numberField(_libaasChildFemaleCtrl, '👧 Child Female Suits', '250')),
                        ],
                      ),
                      const SizedBox(height: Gsp.sp3),
                      Row(
                        children: [
                          Expanded(child: numberField(_libaasAdultMaleCtrl, '👨 Adult Male Suits', '250')),
                          const SizedBox(width: Gsp.sp3),
                          Expanded(child: numberField(_libaasAdultFemaleCtrl, '👩 Adult Female Suits', '250')),
                        ],
                      ),
                      const SizedBox(height: Gsp.sp3),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                        decoration: BoxDecoration(
                          color: c.surfaceSunken,
                          borderRadius: OfficeErp.radius,
                          border: Border.all(color: c.border),
                        ),
                        child: Row(
                          children: [
                            Expanded(child: Text('TOTAL LIBASS LUCKY DRAW WINNERS:', style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w700))),
                            Text('$_libaasTotalSuits WINNERS', style: GText.body2Bold(c.textPrimary)),
                          ],
                        ),
                      ),
                    ],

                    const SizedBox(height: Gsp.sp4),
                    SizedBox(
                      height: 44,
                      child: FilledButton.icon(
                        onPressed: _isDrawing ? null : _runLuckyDraw,
                        icon: _isDrawing
                            ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2))
                            : const Icon(Icons.casino_rounded, size: 18),
                        label: Text(
                          _isDrawing
                              ? 'RUNNING RANDOM WINNER SELECTION...'
                              : 'EXECUTE ${_drawCampaign == 'libaas' ? _libaasTotalSuits : (int.tryParse(_winnerCountCtrl.text.trim()) ?? 1000)} WINNER LUCKY DRAW',
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Recent Winners: 10-by-10 view and All Winners view
              if (_drawWinners.isNotEmpty) ...[
                const SizedBox(height: Gsp.sp3),
                _buildWinnersCard(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWinnersCard() {
    final c = context.comfort;
    final totalCount = _drawWinners.length;
    const pageSize = 10;
    final maxPage = (totalCount / pageSize).ceil();

    final displayItems = _showAllWinnersAtOnce
        ? _drawWinners
        : _drawWinners.skip(_drawWinnersPage * pageSize).take(pageSize).toList();

    final startIndex = _showAllWinnersAtOnce ? 0 : _drawWinnersPage * pageSize;

    Widget headerCell(String t, {int flex = 1, double? width}) {
      final text = Text(t.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.overline(c.textMuted));
      return width != null ? SizedBox(width: width, child: text) : Expanded(flex: flex, child: text);
    }

    return OfficeErpCard(
      expand: false,
      title: 'Lucky Draw Winners ($totalCount)',
      actions: [
        SegmentedButton<bool>(
          showSelectedIcon: false,
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          segments: const [
            ButtonSegment(value: false, label: Text('10 by 10 View')),
            ButtonSegment(value: true, label: Text('All Winners')),
          ],
          selected: {_showAllWinnersAtOnce},
          onSelectionChanged: (v) => setState(() {
            _showAllWinnersAtOnce = v.first;
            if (!_showAllWinnersAtOnce) _drawWinnersPage = 0;
          }),
        ),
      ],
      footer: (!_showAllWinnersAtOnce && maxPage > 1)
          ? SizedBox(
              height: 40,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    'Page ${_drawWinnersPage + 1} of $maxPage  (Winners ${startIndex + 1}–${(startIndex + displayItems.length)} of $totalCount)',
                    style: GText.caption(c.textSecondary),
                  ),
                  IconButton(
                    tooltip: 'Previous page',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(GIcons.back, size: 18),
                    onPressed: _drawWinnersPage > 0 ? () => setState(() => _drawWinnersPage--) : null,
                  ),
                  IconButton(
                    tooltip: 'Next page',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(GIcons.forward, size: 18),
                    onPressed: (_drawWinnersPage + 1) < maxPage ? () => setState(() => _drawWinnersPage++) : null,
                  ),
                  const SizedBox(width: Gsp.sp2),
                ],
              ),
            )
          : null,
      child: Column(
        children: [
          Container(
            height: OfficeErp.headerHeight,
            color: c.surfaceSunken,
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
            child: Row(children: [
              headerCell('#', width: 56),
              headerCell('Name', flex: 4),
              headerCell('CNIC', flex: 3),
              headerCell('Phone', flex: 3),
              headerCell('Pass', flex: 2),
            ]),
          ),
          for (final (idx, w) in displayItems.indexed)
            Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
              decoration: BoxDecoration(
                color: idx.isOdd ? c.surfaceSunken.withValues(alpha: 0.35) : c.surface,
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(children: [
                SizedBox(width: 56, child: OfficeErpCell.mono(context, '#${startIndex + idx + 1}')),
                Expanded(flex: 4, child: Text((w['name'] ?? 'N/A').toString(), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary))),
                Expanded(flex: 3, child: OfficeErpCell.mono(context, 'CNIC: ${w['cnic']}')),
                Expanded(flex: 3, child: OfficeErpCell.text(context, 'Phone: ${w['phone']}')),
                Expanded(
                  flex: 2,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OfficeErpChip((w['winPassNo'] ?? 'PASS-2026').toString(), color: c.warning),
                  ),
                ),
              ]),
            ),
        ],
      ),
    );
  }
}

/// Scan box for the code on the back of a CNIC.
///
/// A USB / 2D barcode scanner works like a keyboard: it "types" the code into
/// the focused box very fast, usually followed by Enter. The box has no input
/// rules (the CNIC field's own formatting would throw away the name), and is
/// read when Enter comes or when typing stops for a moment. A code copied
/// from a phone scanner app can be pasted with Paste or Ctrl+V.
class _CnicScanDialog extends StatefulWidget {
  const _CnicScanDialog();

  @override
  State<_CnicScanDialog> createState() => _CnicScanDialogState();
}

class _CnicScanDialogState extends State<_CnicScanDialog> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  Timer? _settle;
  String? _problem;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    // Phones have no USB scanner: open the camera straight away (2026-12-03:
    // the box asked to type the details instead).
    if (CardPhotoReader.isPhone) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _camera(auto: true);
      });
    }
  }

  @override
  void dispose() {
    _settle?.cancel();
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String _) {
    _settle?.cancel();
    if (_problem != null) setState(() => _problem = null);
    // A scanner types the whole code within a fraction of a second.
    _settle = Timer(const Duration(milliseconds: 350), () => _tryRead(auto: true));
  }

  void _tryRead({bool auto = false}) {
    _settle?.cancel();
    if (_done || !mounted) return; // the scanner's Enter may come after an auto read
    final text = _ctrl.text;
    if (text.trim().isEmpty) return;
    final parsed = CnicParserUtil.parsePdf417Barcode(text);
    if (parsed.isSuccess && parsed.cnic.isNotEmpty) {
      _done = true;
      Navigator.pop(context, parsed);
      return;
    }
    // While someone is still typing by hand, say nothing yet.
    if (auto && text.replaceAll(RegExp(r'[^0-9]'), '').length < 13) return;
    setState(() => _problem = 'No 13-digit CNIC number found in this code. Scan again, or type the CNIC in the form.');
    _ctrl.selection = TextSelection(baseOffset: 0, extentOffset: _ctrl.text.length);
    _focus.requestFocus();
  }

  // ── Photo of the card FRONT, read by Windows (English only) ──
  bool _reading = false;

  // Web: the browser's readers (null in the apps) and what they are doing.
  final CardBytesEngine? _webEngine = kIsWeb ? browserCardEngine() : null;
  String _webStep = '';

  /// Web: a photo from the phone's camera or a chosen file, read in the
  /// browser (text, Urdu name, or the code on the back).
  Future<void> _webPhoto(ImageSource source) async {
    final engine = _webEngine;
    if (engine == null) return;
    _settle?.cancel();
    try {
      final x = await ImagePicker().pickImage(source: source, maxWidth: 2600, maxHeight: 2600, imageQuality: 95);
      if (x == null || !mounted) return;
      setState(() {
        _reading = true;
        _problem = null;
        _webStep = 'Opening the photo…';
      });
      final r = await CardBytesReader.read(await x.readAsBytes(), engine, onStep: (s) {
        if (mounted) setState(() => _webStep = s);
      });
      if (!mounted || _done) return;
      if (r.error.isNotEmpty) {
        setState(() {
          _reading = false;
          _problem = r.error;
        });
        return;
      }
      _done = true;
      Navigator.pop(context, r.read);
    } catch (e) {
      if (mounted) {
        setState(() {
          _reading = false;
          _problem = 'The photo could not be opened ($e).';
        });
      }
    }
  }

  Future<void> _readPhoto(String path) async {
    _settle?.cancel();
    setState(() {
      _reading = true;
      _problem = null;
    });
    // Printed text first (fast); the barcode / QR (back of the card) only
    // when the text gives no CNIC.
    final front = await CardPhotoReader.readCardFront(path);
    final textHasCnic = front.res.ok && CnicParserUtil.parseCardFrontText(front.res.text).cnic.isNotEmpty;
    final code = textHasCnic
        ? (codeFound: false, read: CnicParsedResult.empty())
        : await CardPhotoReader.readCode(path);
    final prepared = front.preparedPath;
    if (prepared != null) {
      try {
        File(prepared).deleteSync();
      } catch (e, st) {
        logQuiet(e, st, 'ramadan_welfare_screen#scan_prepared');
      }
    }
    final res = front.res;
    if (!mounted || _done) return;
    var parsed = code.read.isSuccess ? code.read : CnicParsedResult.empty();
    if (res.ok) parsed = CardPhotoReader.mergeReads(parsed, CnicParserUtil.parseCardFrontText(res.text));
    if (!res.ok && !code.read.isSuccess) {
      setState(() {
        _reading = false;
        _problem = code.codeFound
            ? 'A code was found on the card, but it holds no readable CNIC. Use a photo of the FRONT of the card.'
            : res.error;
      });
      return;
    }
    if (parsed.cnic.isEmpty && parsed.name.isEmpty) {
      setState(() {
        _reading = false;
        _problem = 'No CNIC or name found on this photo. Take it again: front of the card, flat, filling the photo, '
            'good light, no glare.';
      });
      return;
    }
    // Even with a part missing: the user checks and completes it next.
    _done = true;
    Navigator.pop(context, parsed);
  }

  Future<void> _choosePhoto() async {
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'Photo of the FRONT of the CNIC',
      type: FileType.custom,
      allowedExtensions: CardPhotoReader.imageExtensions,
    );
    final path = picked?.files.single.path;
    if (path != null && mounted) await _readPhoto(path);
  }

  /// Phones: a photo from the phone's own camera app or the gallery, then
  /// read like a chosen photo.
  Future<void> _phonePhoto(ImageSource source) async {
    _settle?.cancel();
    try {
      final x = await ImagePicker().pickImage(source: source, maxWidth: 2600, maxHeight: 2600, imageQuality: 95);
      if (x != null && mounted) await _readPhoto(x.path);
    } catch (e) {
      if (mounted) setState(() => _problem = 'The photo could not be opened ($e).');
    }
  }

  /// Live camera ([auto]) or "Take photo" (reads when the button is pressed).
  /// Both stay inside the app; the separate Windows Camera app is no longer
  /// used (its photo folder had to be guessed and it showed a mirrored picture).
  Future<void> _camera({required bool auto}) async {
    _settle?.cancel();
    final r = await showCardLiveCamera(context, auto: auto);
    if (!mounted || _done || r == null) return;
    if (r.cnic.isEmpty && r.name.isEmpty) return;
    _done = true;
    Navigator.pop(context, r);
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (!mounted) return;
    if (text.trim().isEmpty) {
      setState(() => _problem = 'Nothing to paste: copy the scanned code first.');
      return;
    }
    _ctrl.text = text;
    _tryRead();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return _RamadanDialog(
      icon: Icons.qr_code_scanner_rounded,
      tone: c.info,
      title: 'Scan CNIC',
      subtitle: 'Use the scanner, the camera, or paste the card text.',
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _scanStep(c, '1', 'Scanner or pasted text', 'Scan the code on the BACK of the card.'),
          const SizedBox(height: Gsp.sp2),
          TextField(
            controller: _ctrl,
            focusNode: _focus,
            autofocus: !CardPhotoReader.isPhone,
            // Several lines: pasted card text keeps its lines ("Name" / value).
            // A scanner's Enter only adds a line; the pause then reads the code.
            minLines: 1,
            maxLines: 5,
            keyboardType: TextInputType.multiline,
            onChanged: _onChanged,
            decoration: InputDecoration(
              hintText: 'Waiting for the scanner…',
              prefixIcon: const Icon(Icons.qr_code_2_rounded, size: 18),
              suffixIcon: Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: TextButton.icon(
                  onPressed: _paste,
                  icon: const Icon(Icons.content_paste_rounded, size: 16),
                  label: const Text('Paste'),
                ),
              ),
              suffixIconConstraints: const BoxConstraints(minHeight: 36),
              errorText: _problem,
              errorMaxLines: 3,
            ),
          ),
          const SizedBox(height: Gsp.sp2),
          _scanNote(c, 'The code gives the CNIC number. The name usually has to be typed.'),
          const SizedBox(height: 4),
          _scanNote(c, 'Pasting the FRONT text (for example from Google Lens) also fills the name, father / husband name and date of birth.'),
          if (CardPhotoReader.isPhone || CardPhotoReader.isAvailable || _webEngine != null) ...[
            const SizedBox(height: Gsp.sp3),
            Row(children: [
              Expanded(child: Divider(color: c.border)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
                child: Text('OR', style: GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w700)),
              ),
              Expanded(child: Divider(color: c.border)),
            ]),
            const SizedBox(height: Gsp.sp3),
          ],
          if (CardPhotoReader.isPhone) ...[
            _scanStep(c, '2', 'Camera', 'Point the camera at the code on the BACK of the card.'),
            const SizedBox(height: Gsp.sp2),
            if (_reading)
              _readingRow(c)
            else
              _buttonRow([
                FilledButton.icon(
                  onPressed: () => _camera(auto: true),
                  icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                  label: const Text('Scan'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _phonePhoto(ImageSource.camera),
                  icon: const Icon(Icons.photo_camera_rounded, size: 18),
                  label: const Text('Take photo'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _phonePhoto(ImageSource.gallery),
                  icon: const Icon(Icons.photo_library_rounded, size: 18),
                  label: const Text('Upload'),
                ),
              ]),
          ],
          if (_webEngine != null) ...[
            _scanStep(c, '2', 'Photo of the card',
                'Front: reads the details and the Urdu name. Back: reads the code. The reader is downloaded the first time.'),
            const SizedBox(height: Gsp.sp2),
            if (_reading)
              _readingRow(c)
            else
              _buttonRow([
                FilledButton.icon(
                  onPressed: () => _webPhoto(ImageSource.camera),
                  icon: const Icon(Icons.photo_camera_rounded, size: 18),
                  label: const Text('Take photo'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _webPhoto(ImageSource.gallery),
                  icon: const Icon(Icons.image_search_rounded, size: 18),
                  label: const Text('Choose photo'),
                ),
              ]),
          ],
          if (CardPhotoReader.isAvailable) ...[
            _scanStep(c, '2', 'Photo of the FRONT of the card',
                'Reads the English details and the Urdu name. Always compare the Urdu name with the card.'),
            const SizedBox(height: Gsp.sp2),
            if (_reading)
              _readingRow(c)
            else
              _buttonRow([
                FilledButton.icon(
                  onPressed: () => _camera(auto: true),
                  icon: const Icon(Icons.videocam_rounded, size: 18),
                  label: const Text('Live camera'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _camera(auto: false),
                  icon: const Icon(Icons.photo_camera_rounded, size: 18),
                  label: const Text('Take photo'),
                ),
                OutlinedButton.icon(
                  onPressed: _choosePhoto,
                  icon: const Icon(Icons.image_search_rounded, size: 18),
                  label: const Text('Choose photo'),
                ),
              ]),
          ],
          const SizedBox(height: Gsp.sp3),
          _scanNote(c, 'What is read goes straight into the form; correct anything there before saving.', icon: GIcons.checkCircle),
        ],
      ),
      // Footer buttons of one size (user, 2026-12-08).
      actions: [
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: _scanButtonSize),
          onPressed: () => Navigator.pop(context),
          icon: const Icon(GIcons.close, size: 18),
          label: const Text('Cancel'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: _scanButtonSize),
          onPressed: _tryRead,
          icon: const Icon(GIcons.checkCircle, size: 18),
          label: const Text('Fill form'),
        ),
      ],
    );
  }

  /// One size for the scan box's buttons.
  static const _scanButtonSize = Size(140, 44);

  /// "1 · Title" with one short line under it.
  Widget _scanStep(GComfortColors c, String n, String title, String hint) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: c.brandSoft, shape: BoxShape.circle),
            child: Text(n, style: GText.caption(c.brand).copyWith(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: GText.body2Bold(c.textPrimary)),
              Text(hint, style: GText.caption(c.textSecondary)),
            ]),
          ),
        ],
      );

  Widget _scanNote(GComfortColors c, String text, {IconData icon = GIcons.info}) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 14, color: c.textMuted),
          ),
          const SizedBox(width: 6),
          Expanded(child: Text(text, style: GText.caption(c.textSecondary).copyWith(height: 1.35))),
        ],
      );

  Widget _readingRow(GComfortColors c) => Row(children: [
        SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: Text(_webStep.isEmpty ? 'Reading the photo…' : _webStep, style: GText.caption(c.textSecondary)),
        ),
      ]);

  /// Buttons of one width and one height (44) on one line; stacked full width
  /// when too narrow.
  Widget _buttonRow(List<Widget> buttons) => LayoutBuilder(
        builder: (context, box) {
          Widget sized(Widget b) => SizedBox(height: 44, child: b);
          if (box.maxWidth < 400) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, b) in buttons.indexed) ...[
                  if (i > 0) const SizedBox(height: Gsp.sp2),
                  sized(b),
                ],
              ],
            );
          }
          return Row(children: [
            for (final (i, b) in buttons.indexed) ...[
              if (i > 0) const SizedBox(width: Gsp.sp2),
              Expanded(child: sized(b)),
            ],
          ]);
        },
      );
}
/// Urdu / Arabic digits typed on an Urdu keyboard → 0–9, before the field's
/// own digit rules (which would drop them).
class _AsciiDigitsFormatter extends TextInputFormatter {
  const _AsciiDigitsFormatter();
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final t = CnicParserUtil.toAsciiDigits(newValue.text);
    return t == newValue.text ? newValue : newValue.copyWith(text: t);
  }
}

/// Text field that turns right-to-left as soon as it holds Urdu.
class _AutoDirField extends StatelessWidget {
  const _AutoDirField({
    required this.controller,
    required this.label,
    this.hint,
    this.icon,
    this.focusNode,
    this.upperCase = false,
    this.style,
    this.onSubmitted,
  });

  /// Enter in the field (moves on / saves).
  final VoidCallback? onSubmitted;

  final TextEditingController controller;
  final String label;
  final String? hint;
  final IconData? icon;
  final FocusNode? focusNode;
  final bool upperCase;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final urdu = CnicParserUtil.hasUrdu(controller.text);
        return TextField(
          controller: controller,
          focusNode: focusNode,
          style: style,
          textInputAction: onSubmitted == null ? null : TextInputAction.next,
          onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
          textDirection: urdu ? TextDirection.rtl : TextDirection.ltr,
          textAlign: TextAlign.start,
          textCapitalization: upperCase ? TextCapitalization.characters : TextCapitalization.none,
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            prefixIcon: icon == null ? null : Icon(icon, size: 18),
          ),
        );
      },
    );
  }
}

/// Dialog shell of office/offboard_dialog.dart: header with icon tile, title
/// and close; scrolling body; footer actions.
class _RamadanDialog extends StatelessWidget {
  const _RamadanDialog({
    required this.icon,
    required this.tone,
    required this.title,
    required this.body,
    required this.actions,
    this.subtitle,
  });

  final IconData icon;
  final Color tone;
  final String title;
  final String? subtitle;
  final Widget body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 640),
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
                    decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                    child: Icon(icon, color: tone, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary)),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(subtitle!, style: GText.caption(c.textSecondary)),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(GIcons.close, color: c.textSecondary),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: body,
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
                children: actions,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
