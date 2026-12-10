// lib/pages/welfare/ramadan_handover_tab.dart
//
// Hand over (user, 2026-12-09): the ration / libaas is given. Staff read the
// person's CNIC (camera, scanner, or typed), see the entry with the card
// picture saved at entry time (face hidden, details sharp) next to the card
// in front of them, and press "Mark as given". A second hand-over of the same
// entry is refused and says when and by whom it was given.
//
// Entries made on other PCs are looked up in the cloud (one query by CNIC);
// without internet only this PC's entries can be checked, and the screen
// says so.

part of 'ramadan_welfare_screen.dart';

class _HandoverTab extends StatefulWidget {
  const _HandoverTab({super.key, required this.branchId, required this.year, required this.givenHere});
  final String branchId;
  final int year;
  final int givenHere;

  @override
  State<_HandoverTab> createState() => _HandoverTabState();
}

class _HandoverTabState extends State<_HandoverTab> {
  final _cnicCtrl = TextEditingController();
  final _cnicFocus = FocusNode();

  static const _cameraKey = 'ramadan_handover_camera_on';
  late bool _cameraOn = _setting(_cameraKey) && _RamadanWelfareScreenState._cameraPossible;
  int _readAgain = 0;

  /// The CNIC looked up, what was found, and the cloud state.
  String _cnic = '';
  List<Map<String, dynamic>> _entries = [];
  bool _searching = false;
  bool _cloudChecked = false; // the cloud answered
  bool _cloudFailed = false;
  final Set<String> _saving = {};

  /// Card pictures (stored at entry / hand-over), by entry id.
  final Map<String, Map<String, dynamic>?> _pictures = {};
  final Map<String, Map<String, dynamic>?> _givenPictures = {};

  static bool _setting(String key) {
    try {
      return Hive.isBoxOpen('app_settings') && Hive.box('app_settings').get(key) == true;
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_handover#setting_read');
      return false;
    }
  }

  static void _saveSetting(String key, bool v) {
    try {
      if (Hive.isBoxOpen('app_settings')) Hive.box('app_settings').put(key, v);
    } catch (e, st) {
      logQuiet(e, st, 'ramadan_handover#setting_save');
    }
  }

  @override
  void dispose() {
    _cnicCtrl.dispose();
    _cnicFocus.dispose();
    super.dispose();
  }

  void _ok(String msg) => GmwfNotify.done(context, msg);
  void _bad(String msg) => GmwfNotify.failed(context, msg);

  // ── Reading the CNIC ──

  void _onRead(CnicParsedResult r) {
    final n = CnicParserUtil.normalizeCnic(CnicParserUtil.toAsciiDigits(r.cnic));
    if (n.length != 13) return;
    _cnicCtrl.text = CnicParserUtil.formatCnic(n);
    _find();
  }

  Future<void> _openScan() async {
    final parsed = await showDialog<CnicParsedResult>(
      context: context,
      builder: (_) => const _CnicScanDialog(),
    );
    if (!mounted || parsed == null) return;
    _onRead(parsed);
  }

  /// Looks the CNIC up: this PC first (shown at once), then the cloud.
  Future<void> _find() async {
    final n = CnicParserUtil.normalizeCnic(CnicParserUtil.toAsciiDigits(_cnicCtrl.text));
    if (n.length != 13) {
      _bad('Enter the 13-digit CNIC, or read the card.');
      _cnicFocus.requestFocus();
      return;
    }
    final local = RamadanWelfareService.localEntriesFor(n, ramadanYear: widget.year, branchId: widget.branchId);
    setState(() {
      _cnic = n;
      _entries = local;
      _searching = true;
      _cloudChecked = false;
      _cloudFailed = false;
    });
    _loadPictures(local);
    final cloud = await RamadanWelfareService.cloudEntriesFor(n, ramadanYear: widget.year, branchId: widget.branchId);
    if (!mounted || _cnic != n) return;
    final merged = RamadanWelfareService.localEntriesFor(n, ramadanYear: widget.year, branchId: widget.branchId);
    setState(() {
      _searching = false;
      _cloudChecked = cloud != null;
      _cloudFailed = cloud == null;
      _entries = merged;
    });
    _loadPictures(merged);
  }

  Future<void> _loadPictures(List<Map<String, dynamic>> entries) async {
    for (final e in entries) {
      final id = (e['id'] ?? '').toString();
      if (id.isEmpty) continue;
      final pic = await RamadanWelfareService.pictureOf(id);
      final given = RamadanWelfareService.isGiven(e) ? await RamadanWelfareService.pictureOf(id, given: true) : null;
      if (!mounted) return;
      setState(() {
        _pictures[id] = pic;
        _givenPictures[id] = given;
      });
    }
  }

  void _clear() {
    setState(() {
      _cnicCtrl.clear();
      _cnic = '';
      _entries = [];
      _searching = false;
      _cloudChecked = false;
      _cloudFailed = false;
      _readAgain++;
    });
    _cnicFocus.requestFocus();
  }

  /// Whether the lucky draw has been run for this project and Ramadan (then
  /// someone not picked gets a warning before the hand-over).
  bool _drawRan(String campaign) => RamadanWelfareService.getRegistrations(
        campaign: campaign,
        branchId: widget.branchId,
        ramadanYear: widget.year,
        winnersOnly: true,
      ).isNotEmpty;

  Future<void> _give(Map<String, dynamic> entry) async {
    final id = (entry['id'] ?? '').toString();
    if (id.isEmpty || _saving.contains(id)) return;
    final campaign = (entry['campaign'] ?? '').toString();
    final what = _campaignName(campaign);
    if (entry['isWinner'] != true && _drawRan(campaign)) {
      final ok = await confirmGmwf(
        context,
        title: 'Not picked in the lucky draw',
        message: '${entry['name']} was not picked in the $what draw for ${RamadanYear.label(widget.year)}. '
            'Give the $what anyway?',
        confirmLabel: 'Give anyway',
        icon: GIcons.warning,
      );
      if (!ok || !mounted) return;
    }
    setState(() => _saving.add(id));
    try {
      final res = await RamadanWelfareService.markGiven(
        id: id,
        givenBy: _RamadanWelfareScreenState._operatorName(),
      );
      if (!mounted) return;
      if (res['alreadyGiven'] == true) {
        _bad('Already given: ${_givenLine(res)}');
        setState(() => _entries = [for (final e in _entries) (e['id'] == id) ? res : e]);
        return;
      }
      _ok('Given: ${entry['name']} · $what');
      _clear();
    } catch (e) {
      if (mounted) _bad('Could not mark it as given: $e');
    } finally {
      if (mounted) setState(() => _saving.remove(id));
    }
  }

  static String _campaignName(String c) => switch (c) {
        'libaas' => 'libaas',
        'rations' => 'ration',
        _ => 'ration / libaas',
      };

  static String _when(dynamic iso) {
    final d = DateTime.tryParse((iso ?? '').toString());
    if (d == null) return '';
    return DateFormat('dd-MM-yyyy, hh:mm a').format(d.toLocal());
  }

  static String _givenLine(Map r) {
    final by = (r['givenBy'] ?? '').toString();
    final pc = (r['givenOnPc'] ?? '').toString();
    return '${_when(r['givenAt'])}'
        '${by.isNotEmpty ? ' by $by' : ''}'
        '${pc.isNotEmpty ? ' (PC $pc)' : ''}';
  }

  // ── Screen ──

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f2): _openScan,
        const SingleActivator(LogicalKeyboardKey.escape): _clear,
      },
      child: LayoutBuilder(builder: (context, box) {
        final side = _cameraOn && box.maxWidth >= 1100;
        final main = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_cameraOn && !side) ...[_cameraCard(c), const SizedBox(height: Gsp.sp3)],
            _findCard(c),
            const SizedBox(height: Gsp.sp3),
            ..._results(c),
          ],
        );
        return SingleChildScrollView(
          child: Align(
            alignment: AlignmentDirectional.topStart,
            child: side
                ? ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1320),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(child: main),
                      const SizedBox(width: Gsp.sp3),
                      SizedBox(width: 440, child: _cameraCard(c)),
                    ]),
                  )
                : ConstrainedBox(constraints: const BoxConstraints(maxWidth: 900), child: main),
          ),
        );
      }),
    );
  }

  Widget _cameraCard(GComfortColors c) => OfficeErpCard(
        expand: false,
        title: 'Camera: read the person\'s card',
        subtitle: 'Front or back of the card, any way round',
        actions: [
          TextButton.icon(
            onPressed: () => setState(() {
              _cameraOn = false;
              _saveSetting(_cameraKey, false);
            }),
            icon: const Icon(Icons.videocam_off_rounded, size: 16),
            label: const Text('Turn off'),
          ),
        ],
        padding: const EdgeInsets.all(Gsp.sp3),
        child: cardLiveCameraPanel(
          onRead: _onRead,
          // Waits while a person is shown and not yet given / cleared.
          paused: _entries.any((e) => !RamadanWelfareService.isGiven(e)),
          readAgainToken: _readAgain,
        ),
      );

  Widget _findCard(GComfortColors c) {
    final buttons = <Widget>[
          if (_RamadanWelfareScreenState._cameraPossible && !_cameraOn)
            OutlinedButton.icon(
              onPressed: () => setState(() {
                _cameraOn = true;
                _saveSetting(_cameraKey, true);
              }),
              icon: const Icon(Icons.videocam_rounded, size: 16),
              label: const Text('Keep camera on'),
            ),
          OutlinedButton.icon(
            onPressed: _openScan,
            icon: const Icon(Icons.qr_code_scanner_rounded, size: 16),
            label: const Text('Scan (F2)'),
          ),
    ];
    return OfficeErpCard(
        expand: false,
        title: 'Find the person',
        subtitle: 'Hand over for ${RamadanYear.label(widget.year)} · given on this PC: ${widget.givenHere}',
        actions: buttons,
        padding: const EdgeInsets.all(Gsp.sp4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: TextField(
                controller: _cnicCtrl,
                focusNode: _cnicFocus,
                autofocus: !CardPhotoReader.isPhone,
                keyboardType: TextInputType.number,
                onSubmitted: (_) => _find(),
                inputFormatters: [const _AsciiDigitsFormatter(), CNICInputFormatter(), LengthLimitingTextInputFormatter(15)],
                style: GText.body1Bold(c.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'CNIC of the person collecting',
                  hintText: '34101-1234567-1',
                  prefixIcon: Icon(Icons.badge_rounded, size: 18),
                  helperText: 'Enter finds the entry. Esc clears.',
                ),
              ),
            ),
            const SizedBox(width: Gsp.sp3),
            SizedBox(
              height: 48,
              child: FilledButton.icon(
                onPressed: _searching ? null : _find,
                icon: const Icon(GIcons.search, size: 18),
                label: const Text('Find'),
              ),
            ),
          ]),
        ]),
      );
  }

  List<Widget> _results(GComfortColors c) {
    if (_cnic.isEmpty) return const [];
    final out = <Widget>[];
    Widget note(IconData icon, Color color, String text) => Padding(
          padding: const EdgeInsets.only(bottom: Gsp.sp2),
          child: Row(children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: Gsp.sp2),
            Expanded(child: Text(text, style: GText.caption(color))),
          ]),
        );
    if (_searching) {
      out.add(note(Icons.cloud_sync_rounded, c.textMuted, 'Checking the cloud for entries made on other PCs…'));
    } else if (_cloudFailed) {
      out.add(note(GIcons.warning, c.warning,
          'The cloud could not be checked (no internet or the daily limit). Only entries on this PC are shown, '
          'and a hand-over made on another PC may not show here.'));
    }
    if (_entries.isEmpty && !_searching) {
      out.add(OfficeErpCard(
        expand: false,
        padding: const EdgeInsets.all(Gsp.sp4),
        child: Row(children: [
          Icon(GIcons.warning, color: c.danger),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Text(
              'No entry for CNIC ${CnicParserUtil.formatCnic(_cnic)} in ${RamadanYear.label(widget.year)}'
              '${_cloudChecked ? '' : ' on this PC'}. Do not hand over: the person is not registered.',
              style: GText.body2Bold(c.danger),
            ),
          ),
        ]),
      ));
    }
    for (final e in _entries) {
      out.add(_entryCard(c, e));
      out.add(const SizedBox(height: Gsp.sp3));
    }
    return out;
  }

  Widget _entryCard(GComfortColors c, Map<String, dynamic> e) {
    final id = (e['id'] ?? '').toString();
    final given = RamadanWelfareService.isGiven(e);
    final campaign = (e['campaign'] ?? '').toString();
    final winner = e['isWinner'] == true;
    String s(String k) => (e[k] ?? '').toString().trim();

    Widget fact(String label, String value) => value.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 130, child: Text(label, style: GText.caption(c.textMuted))),
              Expanded(
                child: Text(value,
                    textDirection: CnicParserUtil.hasUrdu(value) ? TextDirection.rtl : null,
                    style: GText.body2Bold(c.textPrimary)),
              ),
            ]),
          );

    final facts = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      fact('Name', s('name')),
      fact('Name (Urdu)', s('nameUrdu')),
      fact('Father / husband', s('fatherName')),
      fact('CNIC', s('cnic')),
      fact('Date of birth', s('dateOfBirth')),
      fact('Phone', s('phone')),
      fact('Project', campaign == 'libaas' ? 'GMWF Free Libaas' : 'GMWF Rations'),
      fact('Serial', s('serialNo')),
      fact('Lucky draw', winner ? 'Picked · ${s('winPassNo')}' : (_drawRan(campaign) ? 'Not picked' : '')),
      fact('Registered', '${_when(e['registeredAt'])}${s('operatorName').isNotEmpty ? ' by ${s('operatorName')}' : ''}'),
    ]);

    final picture = _pictureBox(c, id, e);
    final status = given
        ? Container(
            padding: const EdgeInsets.all(Gsp.sp3),
            decoration: BoxDecoration(
              color: c.dangerBg,
              borderRadius: OfficeErp.radius,
              border: Border.all(color: c.danger.withValues(alpha: 0.5)),
            ),
            child: Row(children: [
              Icon(Icons.block_rounded, color: c.danger),
              const SizedBox(width: Gsp.sp3),
              Expanded(
                child: Text('ALREADY GIVEN: ${_givenLine(e)}. Do not give again.', style: GText.body2Bold(c.danger)),
              ),
              if (_givenPictures[id] != null)
                TextButton(
                  onPressed: () => _showPicture(_givenPictures[id]!, 'Picture at hand-over', e),
                  child: const Text('Hand-over picture'),
                ),
            ]),
          )
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (!winner && _drawRan(campaign))
              Padding(
                padding: const EdgeInsets.only(bottom: Gsp.sp2),
                child: Text('Not picked in the lucky draw: you will be asked before giving.',
                    style: GText.caption(c.warning)),
              ),
            Text('Compare the card in front of you with the picture and details, then:',
                style: GText.caption(c.textSecondary)),
            const SizedBox(height: Gsp.sp2),
            SizedBox(
              height: 48,
              child: FilledButton.icon(
                onPressed: _saving.contains(id) ? null : () => _give(e),
                icon: Icon(_saving.contains(id) ? Icons.hourglass_top_rounded : Icons.volunteer_activism_rounded, size: 18),
                label: Text(_saving.contains(id) ? 'Saving…' : 'Mark ${_campaignName(campaign)} as given'),
              ),
            ),
          ]);

    return OfficeErpCard(
      expand: false,
      title: '${s('name')} · ${campaign == 'libaas' ? 'Libaas' : 'Ration'}',
      subtitle: given ? 'Given' : 'Not given yet',
      padding: const EdgeInsets.all(Gsp.sp4),
      child: LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= 640;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (wide)
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 300, child: picture),
              const SizedBox(width: Gsp.sp4),
              Expanded(child: facts),
            ])
          else ...[
            picture,
            const SizedBox(height: Gsp.sp3),
            facts,
          ],
          const SizedBox(height: Gsp.sp3),
          status,
        ]);
      }),
    );
  }

  Widget _pictureBox(GComfortColors c, String id, Map<String, dynamic> e) {
    final loaded = _pictures.containsKey(id);
    final pic = _pictures[id];
    if (pic != null) {
      final bytes = ImageUploadService.decodeBase64ToBytes((pic['jpeg'] ?? '').toString());
      if (bytes != null) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          InkWell(
            onTap: () => _showPicture(pic, 'Card picture saved at entry', e),
            borderRadius: OfficeErp.radius,
            child: ClipRRect(
              borderRadius: OfficeErp.radius,
              child: Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${pic['side'] == 'back' ? 'Back of the card' : 'Card'} saved at entry · face hidden · tap to enlarge',
            style: GText.caption(c.textMuted),
          ),
        ]);
      }
    }
    return Container(
      height: 150,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Text(
        !loaded
            ? 'Loading the card picture…'
            : e['hasCardPicture'] == true
                ? 'The card picture is on the PC that made the entry and is not uploaded yet. Check the details.'
                : 'No card picture: this entry was made by scanner or typing. Check the details against the card.',
        textAlign: TextAlign.center,
        style: GText.caption(c.textMuted),
      ),
    );
  }

  void _showPicture(Map<String, dynamic> pic, String title, Map<String, dynamic> e) {
    GmwfPhotoViewer.show(
      context,
      source: (pic['jpeg'] ?? '').toString(),
      title: title,
      subtitle: '${e['name'] ?? ''} · ${e['cnic'] ?? ''}',
    );
  }
}
