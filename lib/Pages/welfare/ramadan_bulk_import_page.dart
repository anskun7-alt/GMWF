// lib/pages/welfare/ramadan_bulk_import_page.dart
//
// Bulk card photos (user, 2026-12-09): add many card photos (or a whole
// folder of scans) at once; they are read one after another while staff go
// through the results. Every photo is sorted (Ready / Needs details /
// Duplicate / Unreadable) and gets a decision:
//   Save · Fix the details and save · Phone is right · Ask for a new photo
//   (with a reason) · Replace with the new photo · Read again · Skip · Undo.
// Bulk: Save all ready, Ask a new photo for all unreadable, Skip all
// duplicates, and the "new photo needed" list (copied to a folder with a
// CSV list for the people who collect the copies).
// Reading needs this page open; the batch is kept on this PC
// (services/ramadan_bulk_import.dart), so it carries on after a restart.

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:image_picker/image_picker.dart' show ImagePicker;

import '../../services/card_photo_reader.dart';
import '../../services/ramadan_bulk_import.dart';
import '../../services/ramadan_year.dart';
import '../../utils/cnic_parser_util.dart';
import '../../utils/formatters.dart';
import '../../utils/quiet_log.dart';
import '../../widgets/erp/office_erp.dart';
import '../../widgets/gmwf_dialog.dart' show confirmGmwf;
import '../../widgets/gmwf_menu_button.dart';
import '../../widgets/gmwf_notify.dart';
import '../../widgets/gmwf_pickers.dart' show DayFirstDateInputFormatter;

/// Opens the bulk page for [campaign] / [ramadanYear] in [branchId].
Future<void> openRamadanBulkImport(
  BuildContext context, {
  required String campaign,
  required int ramadanYear,
  required String branchId,
  required String operatorName,
}) =>
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => RamadanBulkImportPage(
        campaign: campaign,
        ramadanYear: ramadanYear,
        branchId: branchId,
        operatorName: operatorName,
      ),
    ));

class RamadanBulkImportPage extends StatefulWidget {
  const RamadanBulkImportPage({
    super.key,
    required this.campaign,
    required this.ramadanYear,
    required this.branchId,
    required this.operatorName,
  });
  final String campaign;
  final int ramadanYear;
  final String branchId;
  final String operatorName;

  @override
  State<RamadanBulkImportPage> createState() => _RamadanBulkImportPageState();
}

/// The filter tabs, in order.
enum _View { all, toDo, ready, needsDetails, duplicate, unreadable, newPhoto, saved, skipped }

class _RamadanBulkImportPageState extends State<RamadanBulkImportPage> {
  List<BulkCardItem> _items = [];
  bool _loaded = false;
  bool _paused = false;
  int _reading = 0; // photos being read now
  static const _together = 2; // photos read at the same time
  bool _savingAll = false;
  int _savedNow = 0;
  _View _view = _View.toDo;
  BulkCardItem? _selected;
  Timer? _repaint;
  final _stopwatch = Stopwatch();
  int _readThisRun = 0;

  /// The projects this batch is saved into: Rations, Libaas or both (each
  /// gets its own entry). Remembered on this PC.
  late List<String> _into = [widget.campaign == 'libaas' ? 'libaas' : 'rations'];
  static const _intoKey = 'ramadan_bulk_into';

  String get _project => _into.length == 2
      ? 'GMWF Rations + Free Libaas'
      : _into.first == 'libaas'
          ? 'GMWF Free Libaas'
          : 'GMWF Rations';

  Future<void> _setInto(List<String> into) async {
    _into = into;
    _sort();
    setState(() {});
    try {
      final box = Hive.isBoxOpen('app_settings') ? Hive.box('app_settings') : await Hive.openBox('app_settings');
      await box.put(_intoKey, into);
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_bulk_page#into');
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _repaint?.cancel();
    _paused = true; // stops the reader loop
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final box = Hive.isBoxOpen('app_settings') ? Hive.box('app_settings') : await Hive.openBox('app_settings');
      final saved = box.get(_intoKey);
      if (saved is List) {
        final into = [for (final p in RamadanBulkImport.projects) if (saved.contains(p)) p];
        if (into.isNotEmpty) _into = into;
      }
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_bulk_page#into_read');
    }
    final items = await RamadanBulkImport.load();
    if (!mounted) return;
    _sort(items);
    setState(() {
      _items = items;
      _loaded = true;
    });
    _pump();
  }

  void _sort([List<BulkCardItem>? items]) =>
      RamadanBulkImport.classifyAll(items ?? _items, into: _into, ramadanYear: widget.ramadanYear);

  /// Repaints at most a few times a second while photos are read.
  void _soon() {
    if (_repaint?.isActive ?? false) return;
    _repaint = Timer(const Duration(milliseconds: 400), () {
      if (mounted) setState(() {});
    });
  }

  // ── Reading, one photo after another ──

  void _pump() {
    if (!mounted || _paused) return;
    while (_reading < _together) {
      final next = _items.where((i) => i.status == BulkStatus.waiting && i.open).firstOrNull;
      if (next == null) break;
      _readOne(next);
    }
  }

  Future<void> _readOne(BulkCardItem item) async {
    _reading++;
    if (!_stopwatch.isRunning) _stopwatch.start();
    item.status = BulkStatus.reading;
    _soon();
    try {
      await RamadanBulkImport.read(item);
      _sort();
      await RamadanBulkImport.store(item);
      _readThisRun++;
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_bulk_page#read');
    } finally {
      _reading--;
      if (_reading == 0 && !_items.any((i) => i.status == BulkStatus.waiting)) _stopwatch.stop();
      _soon();
      _pump();
    }
  }

  // ── Adding photos ──

  Future<void> _addFiles() async {
    List<String> paths = [];
    try {
      if (CardPhotoReader.isPhone) {
        final picked = await ImagePicker().pickMultiImage(maxWidth: 2600, maxHeight: 2600, imageQuality: 95);
        paths = picked.map((x) => x.path).toList();
      } else {
        final picked = await FilePicker.platform.pickFiles(
          dialogTitle: 'Card photos (front of the CNIC, several at once)',
          type: FileType.custom,
          allowedExtensions: CardPhotoReader.imageExtensions,
          allowMultiple: true,
        );
        paths = [for (final f in picked?.files ?? const <PlatformFile>[]) if (f.path != null) f.path!];
      }
    } catch (e) {
      if (mounted) GmwfNotify.failed(context, 'The photos could not be opened', why: '$e');
      return;
    }
    await _addPaths(paths);
  }

  Future<void> _addFolder() async {
    final folder = await FilePicker.platform.getDirectoryPath(dialogTitle: 'Folder with card photos / scans');
    if (folder == null) return;
    List<String> paths;
    try {
      paths = RamadanBulkImport.photosInFolder(folder);
    } catch (e) {
      if (mounted) GmwfNotify.failed(context, 'The folder could not be read', why: '$e');
      return;
    }
    if (paths.isEmpty) {
      if (mounted) GmwfNotify.warn(context, 'No photos in that folder', detail: 'Only the folder itself is read, not its sub-folders.');
      return;
    }
    await _addPaths(paths);
  }

  Future<void> _addPaths(List<String> paths) async {
    if (paths.isEmpty || !mounted) return;
    final added = await RamadanBulkImport.add(paths);
    if (!mounted) return;
    setState(() {
      _items = [..._items, ...added];
      if (_view != _View.all && _view != _View.toDo) _view = _View.toDo;
    });
    final skipped = paths.length - added.length;
    GmwfNotify.info(context, '${added.length} photos added',
        detail: skipped > 0 ? '$skipped were already in the list.' : 'They are read one after another.');
    _pump();
  }

  // ── Decisions ──

  Future<void> _store(BulkCardItem item) async {
    _sort();
    await RamadanBulkImport.store(item);
    if (mounted) setState(() {});
  }

  Future<void> _save(BulkCardItem item) async {
    try {
      final why = await RamadanBulkImport.save(
        item,
        into: _into,
        ramadanYear: widget.ramadanYear,
        branchId: widget.branchId,
        operatorName: widget.operatorName,
      );
      _sort();
      if (!mounted) return;
      setState(() {});
      if (why != null) {
        GmwfNotify.warn(context, 'Not saved: ${item.fileName}', detail: why);
      } else {
        GmwfNotify.done(context, 'Saved: ${item.name}', detail: item.savedSerial);
        _selectNext(item);
      }
    } catch (e) {
      if (mounted) GmwfNotify.failed(context, 'Could not save ${item.fileName}', why: '$e');
    }
  }

  Future<void> _saveAllReady() async {
    final ready = _items.where((i) => i.open && i.status == BulkStatus.ready).toList();
    if (ready.isEmpty) return;
    final ok = await confirmGmwf(
      context,
      title: 'Save ${ready.length} ready entries?',
      message: 'Each is saved into $_project${_into.length == 2 ? ' (one entry in each, unless the person is already in one)' : ''}, ${RamadanYear.label(widget.ramadanYear)}. '
          'Photos needing details, duplicates and unreadable ones are not saved.',
      confirmLabel: 'Save ${ready.length}',
    );
    if (!ok || !mounted) return;
    setState(() {
      _savingAll = true;
      _savedNow = 0;
    });
    final reg = RamadanBulkImport.indexes(into: _into, ramadanYear: widget.ramadanYear);
    var failed = 0;
    for (final item in ready) {
      if (!mounted || !_savingAll) break;
      try {
        final why = await RamadanBulkImport.save(
          item,
          into: _into,
          ramadanYear: widget.ramadanYear,
          branchId: widget.branchId,
          operatorName: widget.operatorName,
          registered: reg,
        );
        if (why == null) {
          _savedNow++;
        } else {
          failed++;
        }
      } catch (e, st) {
        failed++;
        logQuiet(e, st, 'ramadan_bulk_page#save_all');
      }
      _soon();
    }
    _sort();
    if (!mounted) return;
    setState(() => _savingAll = false);
    GmwfNotify.done(context, '$_savedNow entries saved',
        detail: failed > 0 ? '$failed could not be saved: see "Needs details" and "Duplicate".' : null);
  }

  Future<void> _askNewPhoto(BulkCardItem item, ReuploadReason reason, {String note = ''}) async {
    item
      ..decision = BulkDecision.newPhoto
      ..reason = reason
      ..reasonNote = note.trim();
    await _store(item);
    _selectNext(item);
  }

  Future<void> _askNewPhotoForAllUnreadable() async {
    final list = _items.where((i) => i.open && i.status == BulkStatus.unreadable).toList();
    if (list.isEmpty) return;
    final ok = await confirmGmwf(
      context,
      title: 'Ask a new photo for ${list.length} unreadable photos?',
      message: 'Each gets the reason the reader suggests (blurry, only the back, faded…). '
          'You can change a reason later, or Undo.',
      confirmLabel: 'Ask for ${list.length} new photos',
    );
    if (!ok) return;
    for (final i in list) {
      i
        ..decision = BulkDecision.newPhoto
        ..reason = i.suggestedReason;
      await RamadanBulkImport.store(i);
    }
    _sort();
    if (mounted) setState(() {});
  }

  Future<void> _skipAllDuplicates() async {
    final list = _items.where((i) => i.open && i.status == BulkStatus.duplicate).toList();
    if (list.isEmpty) return;
    final ok = await confirmGmwf(
      context,
      title: 'Skip ${list.length} duplicates?',
      message: 'They are not saved (the person is registered already, or the same card is twice in this batch).',
      confirmLabel: 'Skip ${list.length}',
    );
    if (!ok) return;
    for (final i in list) {
      i.decision = BulkDecision.skipped;
      i.reasonNote = 'Duplicate';
      await RamadanBulkImport.store(i);
    }
    _sort();
    if (mounted) setState(() {});
  }

  Future<void> _skip(BulkCardItem item, String why) async {
    item
      ..decision = BulkDecision.skipped
      ..reasonNote = why;
    await _store(item);
    _selectNext(item);
  }

  Future<void> _undo(BulkCardItem item) async {
    if (item.decision == BulkDecision.saved) return; // a saved entry is changed in the Vault
    item
      ..decision = BulkDecision.open
      ..reason = null
      ..reasonNote = '';
    await _store(item);
  }

  Future<void> _readAgain(BulkCardItem item) async {
    item
      ..status = BulkStatus.waiting
      ..decision = BulkDecision.open
      ..edited = false
      ..problem = '';
    await RamadanBulkImport.store(item);
    setState(() {});
    _pump();
  }

  Future<void> _replacePhoto(BulkCardItem item) async {
    String? path;
    if (CardPhotoReader.isPhone) {
      path = (await ImagePicker().pickMultiImage(limit: 1)).firstOrNull?.path;
    } else {
      final picked = await FilePicker.platform.pickFiles(
        dialogTitle: 'New photo for ${item.fileName}',
        type: FileType.custom,
        allowedExtensions: CardPhotoReader.imageExtensions,
      );
      path = picked?.files.single.path;
    }
    if (path == null || !mounted) return;
    if (_items.any((i) => i.path == path)) {
      GmwfNotify.warn(context, 'That photo is already in the list');
      return;
    }
    final fresh = await RamadanBulkImport.replace(item, path);
    if (!mounted) return;
    setState(() {
      final at = _items.indexOf(item);
      if (at >= 0) _items[at] = fresh;
      _selected = fresh;
    });
    _pump();
  }

  Future<void> _exportNewPhotoList() async {
    final n = _items.where((i) => i.decision == BulkDecision.newPhoto).length;
    if (n == 0) return;
    final folder = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Folder for the $n photos that need a new one (a list is added)');
    if (folder == null || !mounted) return;
    try {
      final copied = RamadanBulkImport.exportReuploads(_items, folder);
      GmwfNotify.done(context, '$copied photos copied with the list',
          detail: 'new_photos_needed.csv in $folder says what is wrong with each.');
    } catch (e) {
      GmwfNotify.failed(context, 'Could not write to that folder', why: '$e');
    }
  }

  Future<void> _copyNewPhotoList() async {
    await Clipboard.setData(ClipboardData(text: RamadanBulkImport.reuploadCsv(_items)));
    if (mounted) GmwfNotify.done(context, 'List copied', detail: 'Paste it into WhatsApp, Excel or a message.');
  }

  Future<void> _clearFinished() async {
    final n = await RamadanBulkImport.clearFinished();
    if (!mounted) return;
    setState(() {
      _items = _items.where((i) => i.open).toList();
      if (_selected != null && !_items.contains(_selected)) _selected = null;
    });
    GmwfNotify.done(context, '$n finished photos taken off the list', detail: 'The photo files are not touched.');
  }

  Future<void> _clearAll() async {
    final ok = await confirmGmwf(
      context,
      title: 'Empty the whole list?',
      message: 'Every photo is taken off this list, also the ones not decided yet. Saved entries stay saved; '
          'the photo files are not touched.',
      confirmLabel: 'Empty the list',
      danger: true,
    );
    if (!ok) return;
    await RamadanBulkImport.clearAll();
    if (mounted) {
      setState(() {
        _items = [];
        _selected = null;
      });
    }
  }

  /// After a decision, the next photo of the same view still to decide.
  void _selectNext(BulkCardItem done) {
    if (!mounted || _selected != done) return;
    final shown = _shown();
    final at = shown.indexOf(done);
    final next = shown.skip(at + 1).where((i) => i.open).firstOrNull ?? shown.where((i) => i.open).firstOrNull;
    setState(() => _selected = next);
  }

  // ── Views ──

  bool _inView(BulkCardItem i, _View v) => switch (v) {
        _View.all => true,
        _View.toDo => i.open,
        _View.ready => i.open && i.status == BulkStatus.ready,
        _View.needsDetails => i.open && i.status == BulkStatus.needsDetails,
        _View.duplicate => i.open && i.status == BulkStatus.duplicate,
        _View.unreadable => i.open && i.status == BulkStatus.unreadable,
        _View.newPhoto => i.decision == BulkDecision.newPhoto,
        _View.saved => i.decision == BulkDecision.saved,
        _View.skipped => i.decision == BulkDecision.skipped,
      };

  List<BulkCardItem> _shown() => [for (final i in _items) if (_inView(i, _view)) i];

  static const _viewLabels = {
    _View.all: 'All',
    _View.toDo: 'To decide',
    _View.ready: 'Ready',
    _View.needsDetails: 'Needs details',
    _View.duplicate: 'Duplicate',
    _View.unreadable: 'Unreadable',
    _View.newPhoto: 'New photo asked',
    _View.saved: 'Saved',
    _View.skipped: 'Skipped',
  };

  static const _viewIcons = {
    _View.all: Icons.photo_library_rounded,
    _View.toDo: Icons.pending_actions_rounded,
    _View.ready: Icons.check_circle_rounded,
    _View.needsDetails: Icons.edit_note_rounded,
    _View.duplicate: Icons.copy_all_rounded,
    _View.unreadable: Icons.image_not_supported_rounded,
    _View.newPhoto: Icons.add_a_photo_rounded,
    _View.saved: Icons.how_to_reg_rounded,
    _View.skipped: Icons.block_rounded,
  };

  // ── Screen ──

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final waiting = _items.where((i) => i.status == BulkStatus.waiting || i.status == BulkStatus.reading).length;
    final read = _items.length - waiting;
    final count = {for (final v in _View.values) v: _items.where((i) => _inView(i, v)).length};
    final shown = _shown();
    if (_selected != null && !_items.contains(_selected)) _selected = null;

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: OfficeErpPage(
          title: 'Bulk card photos',
          subtitle: '$_project · ${RamadanYear.label(widget.ramadanYear)}',
          icon: Icons.photo_library_rounded,
          breadcrumbs: const ['Welfare', 'Ramadan'],
          onBack: () => Navigator.maybePop(context),
          actions: [
            FilledButton.icon(
              onPressed: _savingAll ? null : _addFiles,
              icon: const Icon(Icons.add_photo_alternate_rounded, size: 18),
              label: const Text('Add photos'),
            ),
            if (!CardPhotoReader.isPhone)
              OutlinedButton.icon(
                onPressed: _savingAll ? null : _addFolder,
                icon: const Icon(Icons.folder_open_rounded, size: 18),
                label: const Text('Add a folder'),
              ),
            GmwfMenuButton<String>(
              items: [
                GmwfMenuItem('newPhotoFolder', 'Copy "new photo" photos + list to a folder…',
                    icon: Icons.drive_folder_upload_rounded, enabled: count[_View.newPhoto]! > 0 && !CardPhotoReader.isPhone),
                GmwfMenuItem('newPhotoCopy', 'Copy the "new photo" list (text)',
                    icon: Icons.content_copy_rounded, enabled: count[_View.newPhoto]! > 0),
                const GmwfMenuItem('clearFinished', 'Take finished photos off the list', icon: Icons.playlist_remove_rounded),
                GmwfMenuItem('clearAll', 'Empty the whole list…', icon: Icons.delete_sweep_rounded, tone: c.danger),
              ],
              onSelected: (v) => switch (v) {
                'newPhotoFolder' => _exportNewPhotoList(),
                'newPhotoCopy' => _copyNewPhotoList(),
                'clearFinished' => _clearFinished(),
                'clearAll' => _clearAll(),
                _ => null,
              },
            ),
          ],
          tabs: OfficeErpTabs(
            labels: [for (final v in _View.values) _viewLabels[v]!],
            icons: [for (final v in _View.values) _viewIcons[v]!],
            counts: [for (final v in _View.values) count[v]],
            selected: _view.index,
            onChanged: (i) => setState(() {
              _view = _View.values[i];
              _selected = null;
            }),
          ),
          stats: OfficeErpStatStrip([
            OfficeErpStat(label: 'Photos', value: '${_items.length}', icon: Icons.photo_library_rounded, color: c.info),
            OfficeErpStat(label: 'Read', value: '$read', icon: Icons.document_scanner_rounded, color: c.brand),
            OfficeErpStat(label: 'Ready', value: '${count[_View.ready]}', icon: Icons.check_circle_rounded, color: c.success),
            OfficeErpStat(
                label: 'New photo needed',
                value: '${count[_View.unreadable]! + count[_View.newPhoto]!}',
                icon: Icons.add_a_photo_rounded,
                color: c.warning),
            OfficeErpStat(label: 'Saved', value: '${count[_View.saved]}', icon: Icons.how_to_reg_rounded, color: c.success),
          ]),
          banner: _banner(c, waiting, read, count),
          child: !_loaded
              ? const Center(child: Text('Loading the list…'))
              : _items.isEmpty
                  ? _empty(c)
                  : LayoutBuilder(builder: (context, box) {
                      final wide = box.maxWidth >= 1000;
                      final list = _list(c, shown);
                      if (!wide || _selected == null) {
                        return list;
                      }
                      return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Expanded(child: list),
                        const SizedBox(width: Gsp.sp3),
                        SizedBox(width: 440, child: _panel(c, _selected!)),
                      ]);
                    }),
        ),
      ),
    );
  }

  Widget _empty(GComfortColors c) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.photo_library_rounded, size: 48, color: c.textMuted),
            const SizedBox(height: Gsp.sp3),
            Text('Add many card photos at once', style: GText.body1Bold(c.textPrimary)),
            const SizedBox(height: Gsp.sp2),
            Text(
              'Choose photos or a folder of scans. Each is read for CNIC, name, father, date of birth and the '
              'phone written on the copy, then sorted: Ready, Needs details, Duplicate, Unreadable. '
              'You decide for each: save, fix, ask for a new photo, or skip.',
              textAlign: TextAlign.center,
              style: GText.body2(c.textSecondary),
            ),
          ]),
        ),
      );

  /// Progress, and the bulk choices for what is waiting.
  Widget? _banner(GComfortColors c, int waiting, int read, Map<_View, int> count) {
    if (_items.isEmpty) return null;
    final perPhoto = _readThisRun > 0 ? _stopwatch.elapsed.inMilliseconds / _readThisRun : 0;
    final left = perPhoto > 0 ? Duration(milliseconds: (perPhoto * waiting).round()) : null;
    String human(Duration d) => d.inHours > 0 ? '${d.inHours} h ${d.inMinutes % 60} min' : '${math0(d.inMinutes)} min';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (waiting > 0 || _savingAll) ...[
        Row(children: [
          Icon(_savingAll ? Icons.save_rounded : Icons.document_scanner_rounded, size: 18, color: c.brand),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Text(
              _savingAll
                  ? 'Saving… $_savedNow done'
                  : _paused
                      ? 'Reading paused: $read of ${_items.length} read'
                      : 'Reading photo ${read + 1} of ${_items.length}'
                          '${left != null ? ' · about ${human(left)} left' : ''} · keep this page open',
              style: GText.body2(c.textPrimary),
            ),
          ),
          if (!_savingAll)
            TextButton.icon(
              onPressed: () => setState(() {
                _paused = !_paused;
                if (!_paused) _pump();
              }),
              icon: Icon(_paused ? Icons.play_arrow_rounded : Icons.pause_rounded, size: 18),
              label: Text(_paused ? 'Go on reading' : 'Pause'),
            )
          else
            TextButton(onPressed: () => setState(() => _savingAll = false), child: const Text('Stop saving')),
        ]),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: _items.isEmpty ? 0 : read / _items.length,
            minHeight: 6,
            color: c.brand,
            backgroundColor: c.border,
          ),
        ),
        const SizedBox(height: Gsp.sp2),
      ],
      Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('Save into', style: GText.body2Bold(c.textPrimary)),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'rations', label: Text('Rations')),
            ButtonSegment(value: 'libaas', label: Text('Libaas')),
            ButtonSegment(value: 'both', label: Text('Both')),
          ],
          selected: {_into.length == 2 ? 'both' : _into.first},
          onSelectionChanged: _savingAll
              ? null
              : (s) => _setInto(s.first == 'both' ? List.of(RamadanBulkImport.projects) : [s.first]),
        ),
      ]),
      const SizedBox(height: Gsp.sp2),
      Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
        FilledButton.icon(
          onPressed: _savingAll || count[_View.ready] == 0 ? null : _saveAllReady,
          icon: const Icon(Icons.how_to_reg_rounded, size: 18),
          label: Text('Save all ready (${count[_View.ready]})'),
        ),
        OutlinedButton.icon(
          onPressed: _savingAll || count[_View.unreadable] == 0 ? null : _askNewPhotoForAllUnreadable,
          icon: const Icon(Icons.add_a_photo_rounded, size: 18),
          label: Text('Ask new photo for all unreadable (${count[_View.unreadable]})'),
        ),
        OutlinedButton.icon(
          onPressed: _savingAll || count[_View.duplicate] == 0 ? null : _skipAllDuplicates,
          icon: const Icon(Icons.copy_all_rounded, size: 18),
          label: Text('Skip all duplicates (${count[_View.duplicate]})'),
        ),
      ]),
    ]);
  }

  static int math0(int v) => v < 1 ? 1 : v;

  Widget _list(GComfortColors c, List<BulkCardItem> shown) {
    if (shown.isEmpty) {
      return Center(child: Text('Nothing here.', style: GText.body2(c.textMuted)));
    }
    return ListView.builder(
      itemCount: shown.length,
      itemExtent: 88,
      itemBuilder: (context, i) => _row(c, shown[i]),
    );
  }

  ({String label, Color color, IconData icon}) _statusLook(GComfortColors c, BulkCardItem i) => switch (i.decision) {
        BulkDecision.saved => (label: 'Saved ${i.savedSerial}', color: c.success, icon: Icons.how_to_reg_rounded),
        BulkDecision.newPhoto => (label: 'New photo asked', color: c.warning, icon: Icons.add_a_photo_rounded),
        BulkDecision.skipped => (label: 'Skipped', color: c.textMuted, icon: Icons.block_rounded),
        BulkDecision.open => switch (i.status) {
            BulkStatus.waiting => (label: 'Waiting', color: c.textMuted, icon: Icons.schedule_rounded),
            BulkStatus.reading => (label: 'Reading…', color: c.info, icon: Icons.document_scanner_rounded),
            BulkStatus.ready => (label: 'Ready', color: c.success, icon: Icons.check_circle_rounded),
            BulkStatus.needsDetails => (label: 'Needs details', color: c.warning, icon: Icons.edit_note_rounded),
            BulkStatus.duplicate => (label: 'Duplicate', color: c.danger, icon: Icons.copy_all_rounded),
            BulkStatus.unreadable => (label: 'Unreadable', color: c.danger, icon: Icons.image_not_supported_rounded),
          },
      };

  Widget _thumb(GComfortColors c, BulkCardItem i, {double width = 96}) {
    final f = File(i.path);
    return ClipRRect(
      borderRadius: BorderRadius.circular(Gr.r2),
      child: SizedBox(
        width: width,
        height: width * 0.63,
        child: f.existsSync()
            ? Image.file(f, fit: BoxFit.cover, cacheWidth: (width * 2).round(), gaplessPlayback: true)
            : ColoredBox(color: c.surfaceSunken, child: Icon(Icons.broken_image_rounded, color: c.textMuted)),
      ),
    );
  }

  Widget _row(GComfortColors c, BulkCardItem i) {
    final look = _statusLook(c, i);
    final selected = identical(i, _selected);
    final details = [
      if (i.cnic.isNotEmpty) i.cnic,
      if (i.name.isNotEmpty) i.name,
      if (i.phone.isNotEmpty) i.phone,
    ].join('  ·  ');
    final note = i.decision == BulkDecision.newPhoto
        ? (i.reason ?? ReuploadReason.other).text
        : i.decision == BulkDecision.skipped
            ? i.reasonNote
            : i.problem;
    return Material(
      color: selected ? c.brand.withValues(alpha: 0.08) : Colors.transparent,
      child: InkWell(
        onTap: () => _open(i),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: Gsp.sp2),
          child: Row(children: [
            _thumb(c, i),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                Row(children: [
                  Icon(look.icon, size: 16, color: look.color),
                  const SizedBox(width: 4),
                  Text(look.label, style: GText.caption(look.color).copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(width: Gsp.sp2),
                  Expanded(
                    child: Text(i.fileName, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                  ),
                ]),
                const SizedBox(height: 2),
                Text(details.isEmpty ? '—' : details,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
                if (note.isNotEmpty)
                  Text(note, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary)),
              ]),
            ),
            const SizedBox(width: Gsp.sp2),
            ..._quickActions(c, i),
          ]),
        ),
      ),
    );
  }

  /// One or two labelled buttons per row for the usual decision.
  List<Widget> _quickActions(GComfortColors c, BulkCardItem i) {
    if (_savingAll) return const [];
    if (!i.open) {
      return [
        if (i.decision != BulkDecision.saved)
          TextButton.icon(onPressed: () => _undo(i), icon: const Icon(Icons.undo_rounded, size: 16), label: const Text('Undo')),
      ];
    }
    return switch (i.status) {
      BulkStatus.ready => [
          FilledButton.icon(onPressed: () => _save(i), icon: const Icon(Icons.save_rounded, size: 16), label: const Text('Save')),
        ],
      BulkStatus.needsDetails => [
          OutlinedButton.icon(onPressed: () => _open(i), icon: const Icon(Icons.edit_rounded, size: 16), label: const Text('Fix')),
        ],
      BulkStatus.duplicate => [
          OutlinedButton.icon(
              onPressed: () => _skip(i, 'Duplicate'), icon: const Icon(Icons.block_rounded, size: 16), label: const Text('Skip')),
        ],
      BulkStatus.unreadable => [
          OutlinedButton.icon(
            onPressed: () => _askNewPhoto(i, i.suggestedReason),
            icon: const Icon(Icons.add_a_photo_rounded, size: 16),
            label: const Text('New photo'),
          ),
        ],
      _ => const [],
    };
  }

  void _open(BulkCardItem i) {
    setState(() => _selected = i);
    if (MediaQuery.sizeOf(context).width < 1000) {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: context.comfort.surface,
        builder: (ctx) => FractionallySizedBox(
          heightFactor: 0.92,
          child: StatefulBuilder(builder: (ctx, setSheet) {
            // Rebuilt with the page (decisions close the sheet below).
            return _panel(context.comfort, i, inSheet: true);
          }),
        ),
      ).whenComplete(() {
        if (mounted) setState(() {});
      });
    }
  }

  // ── Record panel: big photo, fields, every decision ──

  Widget _panel(GComfortColors c, BulkCardItem i, {bool inSheet = false}) => _BulkPanel(
        key: ValueKey(i.path),
        item: i,
        look: _statusLook(c, i),
        busy: _savingAll,
        onClose: () {
          if (inSheet) Navigator.maybePop(context);
          setState(() => _selected = null);
        },
        onChanged: () => _store(i),
        onSave: () async {
          await _save(i);
          if (inSheet && mounted && !i.open) Navigator.maybePop(context);
        },
        onNewPhoto: (r, note) async {
          await _askNewPhoto(i, r, note: note);
          if (inSheet && mounted) Navigator.maybePop(context);
        },
        onReplace: () async {
          if (inSheet) Navigator.maybePop(context);
          await _replacePhoto(i);
        },
        onReadAgain: () async {
          if (inSheet) Navigator.maybePop(context);
          await _readAgain(i);
        },
        onSkip: (why) async {
          await _skip(i, why);
          if (inSheet && mounted) Navigator.maybePop(context);
        },
        onUndo: () => _undo(i),
        thumb: _thumb,
      );
}

class _BulkPanel extends StatefulWidget {
  const _BulkPanel({
    super.key,
    required this.item,
    required this.look,
    required this.busy,
    required this.onClose,
    required this.onChanged,
    required this.onSave,
    required this.onNewPhoto,
    required this.onReplace,
    required this.onReadAgain,
    required this.onSkip,
    required this.onUndo,
    required this.thumb,
  });
  final BulkCardItem item;
  final ({String label, Color color, IconData icon}) look;
  final bool busy;
  final VoidCallback onClose;
  final Future<void> Function() onChanged;
  final Future<void> Function() onSave;
  final Future<void> Function(ReuploadReason reason, String note) onNewPhoto;
  final Future<void> Function() onReplace;
  final Future<void> Function() onReadAgain;
  final Future<void> Function(String why) onSkip;
  final Future<void> Function() onUndo;
  final Widget Function(GComfortColors c, BulkCardItem i, {double width}) thumb;

  @override
  State<_BulkPanel> createState() => _BulkPanelState();
}

class _BulkPanelState extends State<_BulkPanel> {
  late final _cnic = TextEditingController(text: widget.item.cnic);
  late final _name = TextEditingController(text: widget.item.name);
  late final _phone = TextEditingController(text: widget.item.phone);
  late final _father = TextEditingController(text: widget.item.fatherName);
  late final _dob = TextEditingController(text: widget.item.dob);
  final _note = TextEditingController();
  late ReuploadReason _reason = widget.item.reason ?? widget.item.suggestedReason;
  bool _askingPhoto = false;
  int _turns = 0; // view only: turn the photo to read it

  BulkCardItem get i => widget.item;

  @override
  void dispose() {
    for (final c in [_cnic, _name, _phone, _father, _dob, _note]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Takes the typed values; the photo then counts as checked by a person.
  Future<void> _apply() async {
    i
      ..cnic = _cnic.text.trim()
      ..name = CnicParserUtil.hasUrdu(_name.text) ? _name.text.trim() : _name.text.trim().toUpperCase()
      ..phone = _phone.text.trim()
      ..fatherName = _father.text.trim()
      ..dob = _dob.text.trim()
      ..edited = true;
    if (i.status == BulkStatus.unreadable && CnicParserUtil.normalizeCnic(i.cnic).length == 13) {
      i.status = BulkStatus.needsDetails; // typed from the photo by a person
    }
    await widget.onChanged();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final open = i.open && !widget.busy;
    Widget field(TextEditingController ctrl, String label,
            {List<TextInputFormatter>? fmt, TextInputType? type, String? hint, String? helper}) =>
        Padding(
          padding: const EdgeInsets.only(bottom: Gsp.sp2),
          child: TextField(
            controller: ctrl,
            enabled: open,
            keyboardType: type,
            inputFormatters: fmt,
            onSubmitted: (_) => _apply(),
            decoration: InputDecoration(labelText: label, hintText: hint, helperText: helper, isDense: true),
          ),
        );

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp1, Gsp.sp2),
          child: Row(children: [
            Icon(widget.look.icon, color: widget.look.color, size: 20),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Text('${widget.look.label} · ${i.fileName}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
            ),
            IconButton(tooltip: 'Close', onPressed: widget.onClose, icon: Icon(GIcons.close, color: c.textSecondary)),
          ]),
        ),
        Divider(height: 1, color: c.border),
        Expanded(
          child: ListView(padding: const EdgeInsets.all(Gsp.sp3), children: [
            // The photo itself (only shown here for checking; nothing of it
            // is kept with the entry).
            ClipRRect(
              borderRadius: OfficeErp.radius,
              child: ColoredBox(
                color: Colors.black,
                child: SizedBox(
                  height: 240,
                  child: InteractiveViewer(
                    maxScale: 6,
                    child: RotatedBox(
                      quarterTurns: _turns,
                      child: File(i.path).existsSync()
                          ? Image.file(File(i.path), fit: BoxFit.contain, cacheWidth: 1600)
                          : Center(child: Text('Photo file not found', style: GText.caption(Colors.white))),
                    ),
                  ),
                ),
              ),
            ),
            Row(children: [
              TextButton.icon(
                onPressed: () => setState(() => _turns = (_turns + 1) % 4),
                icon: const Icon(Icons.rotate_right_rounded, size: 16),
                label: const Text('Turn photo'),
              ),
              const Spacer(),
              Text('Scroll / pinch to zoom', style: GText.caption(c.textMuted)),
            ]),
            if (i.problem.isNotEmpty && i.open) ...[
              Container(
                padding: const EdgeInsets.all(Gsp.sp2),
                decoration: BoxDecoration(
                  color: widget.look.color.withValues(alpha: 0.10),
                  borderRadius: OfficeErp.radius,
                  border: Border.all(color: widget.look.color.withValues(alpha: 0.5)),
                ),
                child: Text(i.problem, style: GText.body2Bold(widget.look.color)),
              ),
              const SizedBox(height: Gsp.sp3),
            ],
            if (!i.open)
              Padding(
                padding: const EdgeInsets.only(bottom: Gsp.sp3),
                child: Text(
                  switch (i.decision) {
                    BulkDecision.saved => 'Saved as ${i.savedSerial}. Changes now go through the Beneficiary Vault.',
                    BulkDecision.newPhoto =>
                      'New photo asked: ${(i.reason ?? ReuploadReason.other).text}${i.reasonNote.isEmpty ? '' : ' — ${i.reasonNote}'}',
                    BulkDecision.skipped => 'Skipped${i.reasonNote.isEmpty ? '' : ': ${i.reasonNote}'}',
                    BulkDecision.open => '',
                  },
                  style: GText.body2Bold(widget.look.color),
                ),
              ),
            field(_cnic, 'CNIC *',
                type: TextInputType.number,
                fmt: [CNICInputFormatter(), LengthLimitingTextInputFormatter(15)],
                hint: '34101-1234567-1'),
            field(_name, 'Full name (as on the card) *', hint: 'Type it when the card shows Urdu only'),
            field(_phone, 'Mobile phone * (11 digits)',
                type: TextInputType.phone,
                fmt: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
                helper: i.phoneNote.isNotEmpty && !i.edited ? i.phoneNote : null),
            Row(children: [
              Expanded(flex: 3, child: field(_father, 'Father / husband')),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                flex: 2,
                child: field(_dob, 'Date of birth',
                    type: TextInputType.number, fmt: [const DayFirstDateInputFormatter()], hint: 'dd-mm-yyyy'),
              ),
            ]),
            if (open) ...[
              const SizedBox(height: Gsp.sp2),
              // Decisions, the usual one first.
              Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
                FilledButton.icon(
                  onPressed: () async {
                    await _apply();
                    await widget.onSave();
                  },
                  icon: const Icon(Icons.save_rounded, size: 18),
                  label: Text(i.status == BulkStatus.ready && !i.edited ? 'Save entry' : 'Use these details and save'),
                ),
                OutlinedButton.icon(
                  onPressed: _apply,
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: Text(i.phoneNote.isNotEmpty && !i.edited ? 'Phone is right (checked)' : 'Keep changes'),
                ),
              ]),
              const SizedBox(height: Gsp.sp3),
              Divider(color: c.border),
              Text('Photo not good enough?', style: GText.body2Bold(c.textPrimary)),
              const SizedBox(height: Gsp.sp2),
              if (!_askingPhoto)
                Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _askingPhoto = true),
                    icon: const Icon(Icons.add_a_photo_rounded, size: 18),
                    label: const Text('Ask for a new photo…'),
                  ),
                  OutlinedButton.icon(
                    onPressed: widget.onReplace,
                    icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                    label: const Text('I have the new photo: replace'),
                  ),
                  OutlinedButton.icon(
                    onPressed: widget.onReadAgain,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Read again'),
                  ),
                ])
              else ...[
                Text('Why? (goes on the list for the person who collects the copies)',
                    style: GText.caption(c.textSecondary)),
                const SizedBox(height: Gsp.sp2),
                Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
                  for (final r in ReuploadReason.values)
                    ChoiceChip(
                      label: Text(r.text),
                      selected: _reason == r,
                      onSelected: (_) => setState(() => _reason = r),
                    ),
                ]),
                const SizedBox(height: Gsp.sp2),
                TextField(controller: _note, decoration: const InputDecoration(labelText: 'Note (optional)', isDense: true)),
                const SizedBox(height: Gsp.sp2),
                Row(children: [
                  TextButton(onPressed: () => setState(() => _askingPhoto = false), child: const Text('Cancel')),
                  const Spacer(),
                  FilledButton.icon(
                    onPressed: () => widget.onNewPhoto(_reason, _note.text),
                    icon: const Icon(Icons.add_a_photo_rounded, size: 18),
                    label: const Text('Ask for a new photo'),
                  ),
                ]),
              ],
              const SizedBox(height: Gsp.sp3),
              Divider(color: c.border),
              Text('Not to be saved?', style: GText.body2Bold(c.textPrimary)),
              const SizedBox(height: Gsp.sp2),
              Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
                for (final why in const ['Duplicate', 'Not eligible', 'Not a CNIC', 'Other'])
                  OutlinedButton(onPressed: () => widget.onSkip(why), child: Text('Skip: $why')),
              ]),
            ] else if (i.decision != BulkDecision.saved && !widget.busy)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: widget.onUndo,
                  icon: const Icon(Icons.undo_rounded, size: 18),
                  label: const Text('Undo this decision'),
                ),
              ),
          ]),
        ),
      ]),
    );
  }
}

