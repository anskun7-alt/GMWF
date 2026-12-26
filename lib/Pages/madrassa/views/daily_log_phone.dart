part of 'daily_log_view.dart';

// Daily log on phones (user, 2026-12-18: "the list feels overwhelming … the main data edits
// happen when a student's dialog is opened and only show what is marked and what left").
//
// The list row only SHOWS the day: attendance, what is done (green) and what is still
// left (amber). Every mark is made in the student window: big Present / Leave / Absent
// tiles, On time / Late, Uniform and Parent replied tiles, PTM, and the lesson (Sabak with
// its para, Sabqi, Manzil — or Ruku and Qaida for Nazra). Same fields, same save.

/// What the list says about one student's day.
class _DaySummary {
  final String state; // present / late / leave / absent / unmarked / request
  final List<String> done;
  final List<String> left;
  const _DaySummary(this.state, this.done, this.left);
}

extension _PhoneDailyLog on _DailyLogViewState {
  /// Phone strip above the list (user, 2026-12-18): "Mark the rest present" (only students
  /// nobody has marked yet: never changes a mark already made) and the "Still to do" filter.
  Widget _phoneTodoStrip(
    BuildContext context, {
    required List<Map<String, dynamic>> shown,
    required List<Map<String, dynamic>> scoped,
    required Map<String, dynamic> logData,
    required bool nazraOnly,
    required bool isReadOnly,
  }) {
    _shownOrder = shown;
    final c = context.comfort;
    final urdu = context.isUrdu;
    final unmarked = <String>[];
    var todo = 0;
    for (final s in scoped) {
      final sId = (s['id'] ?? '').toString();
      final v = _viewOf(sId, logData);
      final sum = _summaryOf(s, v, nazra: _DailyLogViewState._isNazraStudent(s, nazraOnly), urdu: urdu);
      if (sum.state == 'unmarked') unmarked.add(sId);
      if (sum.left.isNotEmpty) todo++;
    }
    final filterOn = _statusFilter == 'todo';
    if (unmarked.isEmpty && todo == 0 && !filterOn) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.fromLTRB(Gsp.sp2, 6, Gsp.sp2, 6),
      decoration: BoxDecoration(color: c.surfaceSunken, border: Border(bottom: BorderSide(color: c.border))),
      child: Row(children: [
        if (unmarked.isNotEmpty && !isReadOnly)
          Expanded(
            child: FilledButton.tonalIcon(
              style: FilledButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 10)),
              onPressed: () {
                for (final id in unmarked) {
                  _updateAttendanceSilent(id, 'present');
                }
                _rebuild();
              },
              icon: const Icon(GIcons.checkCircle, size: 16),
              // A little smaller on a narrow phone rather than cut: the count comes last.
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  urdu ? 'باقی ${unmarked.length} کو حاضر لگائیں' : 'Mark the rest present (${unmarked.length})',
                  maxLines: 1,
                ),
              ),
            ),
          )
        else
          Expanded(
            child: Text(
              todo == 0 ? (urdu ? 'سب کام مکمل' : 'Everything done') : (urdu ? '$todo طلبہ کا کام باقی' : '$todo students have something left'),
              style: GText.caption(todo == 0 ? c.success : c.textSecondary).copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        const SizedBox(width: 6),
        FilterChip(
          visualDensity: VisualDensity.compact,
          selected: filterOn,
          onSelected: (on) {
            _statusFilter = on ? 'todo' : 'all';
            _rebuild();
          },
          // Visible: on the web the chip is measured before its font has loaded, and then
          // faded the count out.
          label: Text(urdu ? 'کام باقی ($todo)' : 'Still to do ($todo)', softWrap: false, overflow: TextOverflow.visible),
        ),
      ]),
    );
  }

  _DaySummary _summaryOf(Map<String, dynamic> s, Map<String, dynamic> v, {required bool nazra, required bool urdu}) {
    if (_DailyLogViewState._isPendingLeave(v)) return const _DaySummary('request', [], []);
    final raw = v['attendance']?.toString();
    if (raw == null || raw.isEmpty) {
      return _DaySummary('unmarked', const [], [urdu ? 'حاضری' : 'Attendance']);
    }
    if (raw == 'leave') return const _DaySummary('leave', [], []);
    if (raw != 'present') return const _DaySummary('absent', [], []);
    final late = v['isLate'] == true || v['timing'] == 'late';
    final done = <String>[];
    final left = <String>[];
    void check(bool ok, String label) => (ok ? done : left).add(label);
    check(v['uniform'] == true, urdu ? 'یونیفارم' : 'Uniform');
    check(v['parentReplied'] == true, urdu ? 'جواب' : 'Reply');
    final lines = _DailyLogViewState._asInt(v['sabakLines']);
    final para = _DailyLogViewState._asInt(v['sabakPara']);
    if (lines > 0) {
      done.add(urdu
          ? 'سبق $lines لائنیں${para > 0 ? ' · پارہ $para' : ''}'
          : 'Sabak $lines lines${para > 0 ? ' · Para $para' : ''}');
    } else {
      left.add(urdu ? 'سبق' : 'Sabak');
    }
    bool set(String key) {
      final r = v[key]?.toString();
      return r != null && r.isNotEmpty && r != '-' && r != '0';
    }

    if (nazra) {
      check(set('ruku'), urdu ? 'رکوع' : 'Ruku');
    } else {
      check(set('sabkiRatio'), urdu ? 'سبقی' : 'Sabqi');
      check(set('manzilRatio'), urdu ? 'منزل' : 'Manzil');
    }
    return _DaySummary(late ? 'late' : 'present', done, left);
  }

  /// Phone list row: name, one attendance chip, then done (green) and left (amber).
  Widget _phoneRow(
    BuildContext context,
    Map<String, dynamic> s,
    Map<String, dynamic> v, {
    required bool nazra,
    required bool selected,
    required bool unsaved,
    required String sub,
    required bool isReadOnly,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final sId = (s['id'] ?? '').toString();
    final name = (s['name'] ?? '—').toString();
    final sum = _summaryOf(s, v, nazra: nazra, urdu: urdu);
    final arrival = (v['arrivalTime'] ?? '').toString().replaceAll(' ', '');

    final (String label, Color tone, IconData icon) = switch (sum.state) {
      'present' => (context.l.present, c.success, GIcons.checkCircle),
      'late' => ('${context.l.late}${arrival.isEmpty ? '' : ' $arrival'}', c.warning, GIcons.time),
      'leave' => (context.l.leave, c.info, GIcons.event),
      'absent' => (context.l.absent, c.danger, GIcons.cancel),
      'request' => (urdu ? 'رخصت کی درخواست' : 'Leave request', _amberText, GIcons.notifications),
      _ => (urdu ? 'نشان نہیں لگا' : 'Not marked', c.textMuted, GIcons.time),
    };
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: sum.state == 'unmarked' ? 0.08 : 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: tone.withValues(alpha: 0.45)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 13, color: tone),
        const SizedBox(width: 4),
        Text(label, style: GText.micro(tone).copyWith(fontWeight: FontWeight.w700)),
      ]),
    );

    Widget tag(String text, Color tone, IconData icon) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(color: tone.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(6)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 12, color: tone),
            const SizedBox(width: 3),
            Flexible(child: Text(text, style: GText.micro(tone).copyWith(fontWeight: FontWeight.w600))),
          ]),
        );

    final isOvertime = MadrassaOvertimeRules.isOvertime(v);
    final overtimeReleased = MadrassaOvertimeRules.isReleased(v);
    final leaveReason = (sum.state == 'leave' || sum.state == 'request') ? (v['leaveReason'] ?? '').toString().trim() : '';
    final details = <Widget>[
      if (isOvertime)
        tag(
          MadrassaOvertimeRules.shortBadge(v, urdu: urdu),
          overtimeReleased ? c.success : c.danger,
          overtimeReleased ? GIcons.checkCircle : Icons.schedule_rounded,
        ),
      for (final d in sum.done) tag(d, c.success, GIcons.check),
      if (sum.left.isNotEmpty) tag('${urdu ? 'باقی' : 'Left'}: ${sum.left.join(' · ')}', _amberText, GIcons.time),
    ];

    return Material(
      color: selected ? c.brandSoft : c.surface,
      child: InkWell(
        onTap: sum.state == 'request' && !isReadOnly
            ? () => _openLeaveRequest(_LeaveRequest(dateKey: _dateKey, studentId: sId, student: s, log: v))
            : () => _openStudent(s),
        child: Container(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2 + 2, Gsp.sp2, Gsp.sp2 + 2),
          decoration: BoxDecoration(
            border: BorderDirectional(
              bottom: BorderSide(color: c.border),
              start: BorderSide(color: selected ? c.brand : (unsaved ? c.warning : Colors.transparent), width: 3),
            ),
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _studentAvatar(s, sId, name),
            const SizedBox(width: Gsp.sp2 + 2),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: MadrassaUrduAwareText(name, color: c.textPrimary)),
                  const SizedBox(width: Gsp.sp2),
                  chip,
                ]),
                const SizedBox(height: 2),
                Text.rich(
                  TextSpan(children: [
                    TextSpan(
                      text: '${urdu ? 'رول' : 'Roll'} ${_DailyLogViewState._rollOf(s)}',
                      style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w800),
                    ),
                    TextSpan(text: ' · $sub'),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GText.micro(c.textMuted),
                ),
                if (leaveReason.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  MadrassaUrduAwareText(leaveReason, color: c.textSecondary, size: 11, bold: false),
                ],
                if ((v['teacherNote'] ?? '').toString().trim().isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Row(children: [
                    Icon(GIcons.edit, size: 12, color: c.brand),
                    const SizedBox(width: 4),
                    Expanded(
                      child: MadrassaUrduAwareText((v['teacherNote']).toString().trim(), color: c.textSecondary, size: 11, bold: false),
                    ),
                  ]),
                ],
                if (details.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(spacing: 4, runSpacing: 4, children: details),
                ],
                if (unsaved) ...[
                  const SizedBox(height: 4),
                  Text(urdu ? 'ابھی محفوظ نہیں ہوا' : 'Not saved yet', style: GText.micro(c.warning).copyWith(fontWeight: FontWeight.w600)),
                ],
              ]),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Icon(GIcons.chevronRight, size: 18, color: c.textMuted),
            ),
          ]),
        ),
      ),
    );
  }

  // ── Window header (phone), user 2026-12-18: "still needs a better visual design" ──
  Widget _phoneHeader(
    BuildContext context,
    Map<String, dynamic> s, {
    String? position,
    VoidCallback? onPrev,
    VoidCallback? onNext,
    required VoidCallback onClose,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final sId = (s['id'] ?? '').toString();
    final name = (s['name'] ?? '—').toString();
    final nazra = _DailyLogViewState._isNazraStudent(s, LocalStorageService.isMadrassaNazraOnly(_effectiveBranch));
    final session = (s['session'] ?? 'morning').toString().toLowerCase().trim();

    Widget tag(String text, {Color? tone}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: (tone ?? c.textSecondary).withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(text, style: GText.micro(tone ?? c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
        );

    Widget roundButton(IconData icon, String tip, VoidCallback? onTap) => Material(
          color: onTap == null ? c.surfaceSunken : c.surface,
          shape: CircleBorder(side: BorderSide(color: c.border)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: Tooltip(
              message: tip,
              child: SizedBox(width: 36, height: 36, child: Icon(icon, size: 18, color: onTap == null ? c.textMuted : c.textPrimary)),
            ),
          ),
        );

    final records = MadrassaStudentLinks.menu(
      context: context,
      branchId: _effectiveBranch,
      studentId: sId,
      studentData: s,
      username: widget.editorName,
      role: widget.editorRole,
      year: _selectedDate.year,
      month: _selectedDate.month,
      showLedger: !widget.editorRole.toLowerCase().contains('teacher'),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(999), border: Border.all(color: c.border)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(GIcons.report, size: 16, color: c.brand),
          const SizedBox(width: 6),
          Text(urdu ? 'ریکارڈ' : 'Records', style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
          Icon(GIcons.chevronDown, size: 16, color: c.textMuted),
        ]),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: c.brandSoft,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp2, Gsp.sp2),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        // Drag handle: it is a sheet.
        Container(
          width: 36,
          height: 4,
          margin: const EdgeInsets.only(bottom: Gsp.sp2),
          decoration: BoxDecoration(color: c.textMuted.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(2)),
        ),
        Row(children: [
          Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: c.brand, width: 1.5)),
            child: _studentAvatar(s, sId, name),
          ),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              MadrassaUrduAwareText(name, color: c.textPrimary, size: 17),
              const SizedBox(height: 4),
              Wrap(spacing: 4, runSpacing: 4, children: [
                tag('${urdu ? 'رول' : 'Roll'} ${_DailyLogViewState._rollOf(s)}', tone: c.brand),
                tag(nazra ? (urdu ? 'ناظرہ' : 'Nazra') : (urdu ? 'حفظ' : 'Hifz')),
                tag(_sessionLabel(session)),
              ]),
            ]),
          ),
          roundButton(GIcons.close, urdu ? 'بند کریں' : 'Close', onClose),
        ]),
        const SizedBox(height: Gsp.sp2),
        Row(children: [
          if (position != null) ...[
            roundButton(GIcons.back, urdu ? 'پچھلا طالب علم' : 'Previous student', onPrev),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                urdu ? 'طالب علم $position' : 'Student ${position.replaceAll(" / ", " of ")}',
                style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            roundButton(GIcons.forward, urdu ? 'اگلا طالب علم' : 'Next student', onNext),
          ],
          const Spacer(),
          records,
        ]),
      ]),
    );
  }

  // ── Phone header (user, 2026-12-18: "relayout this whole area") ────────────────

  /// The leave-request bell as a tile beside Sync in the hub's phone top bar.
  Widget _phoneBellTile(BuildContext context, List<_LeaveRequest> requests) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    return Badge(
      isLabelVisible: requests.isNotEmpty,
      backgroundColor: _amber,
      label: Text('${requests.length}'),
      offset: const Offset(-2, 2),
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: requests.isEmpty ? c.surfaceSunken : _amber.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: requests.isEmpty ? c.border : _amber.withValues(alpha: 0.5)),
        ),
        child: IconButton(
          padding: EdgeInsets.zero,
          tooltip: urdu ? 'رخصت کی درخواستیں' : 'Leave requests',
          onPressed: () => _showLeaveInbox(requests),
          icon: Icon(GIcons.notifications, size: 18, color: requests.isEmpty ? c.brand : _amberText),
        ),
      ),
    );
  }

  /// One card: ‹ [day + Islamic date] › and a small line under it.
  Widget _phoneDateCard(BuildContext context, {required String hijri, required String caption, Widget? trailing}) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final isToday = DateUtils.isSameDay(_selectedDate, DateTime.now());
    Widget arrow(IconData icon, String tip, VoidCallback onTap) => Material(
          color: c.surface,
          shape: CircleBorder(side: BorderSide(color: c.border)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: Tooltip(message: tip, child: SizedBox(width: 40, height: 40, child: Icon(icon, size: 18, color: c.textPrimary))),
          ),
        );
    return Container(
      color: c.surface,
      padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp2),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          arrow(GIcons.back, urdu ? 'پچھلا دن' : 'Previous day', () => _goToDate(_selectedDate.subtract(const Duration(days: 1)))),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Material(
              color: c.brandSoft,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _pickDate,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.brand.withValues(alpha: 0.35)),
                  ),
                  child: Row(children: [
                    Icon(GIcons.calendar, size: 18, color: c.brand),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(
                      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                        // A little smaller on a narrow phone rather than cut: the year comes last.
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            DateFormat('EEE, dd-MM-yyyy').format(_selectedDate),
                            maxLines: 1,
                            style: GText.label(c.textPrimary).copyWith(fontWeight: FontWeight.w800),
                          ),
                        ),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(hijri, maxLines: 1, style: GText.micro(c.brand).copyWith(fontWeight: FontWeight.w700)),
                        ),
                      ]),
                    ),
                    Icon(GIcons.chevronDown, size: 18, color: c.textMuted),
                  ]),
                ),
              ),
            ),
          ),
          const SizedBox(width: Gsp.sp2),
          arrow(GIcons.forward, urdu ? 'اگلا دن' : 'Next day', () => _goToDate(_selectedDate.add(const Duration(days: 1)))),
          if (trailing != null) ...[const SizedBox(width: 4), trailing],
        ]),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: Text(isToday ? '${urdu ? 'آج' : 'Today'}  ·  $caption' : caption,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
          ),
          if (!isToday)
            ActionChip(
              visualDensity: VisualDensity.compact,
              avatar: Icon(GIcons.calendar, size: 14, color: c.brand),
              label: Text(urdu ? 'آج پر جائیں' : 'Go to today'),
              onPressed: () => _goToDate(DateTime.now()),
            ),
        ]),
      ]),
    );
  }

  /// A menu button of the phone toolbar: icon with its word under it. [dot] = something is
  /// waiting in it (or a filter is on).
  Widget _phoneMenuFace(BuildContext context, IconData icon, String label, {Color? dot}) {
    final c = context.comfort;
    return SizedBox(
      width: 52,
      height: 44,
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Badge(isLabelVisible: dot != null, smallSize: 8, backgroundColor: dot, child: Icon(icon, size: 20, color: c.textSecondary)),
        const SizedBox(height: 2),
        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.micro(c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
      ]),
    );
  }

  /// The Leave (L) switch, on the page itself (user, 2026-12-26: it was inside the filter
  /// menu, "that is really bad because user has to find it"). HQ roles only.
  Widget _phoneLeaveSwitch(BuildContext context, bool allowLeave) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    return MergeSemantics(
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: c.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _setAllowLeave(!allowLeave),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, 2, Gsp.sp2, 2),
            child: Row(children: [
              Icon(GIcons.event, size: 18, color: allowLeave ? c.info : c.textMuted),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(urdu ? 'رخصت (L) کی اجازت' : 'Leave (L) allowed',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.label(c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
                  Text(
                    allowLeave
                        ? (urdu ? 'سب رخصت لگا سکتے ہیں' : 'Everyone can mark Leave')
                        : (urdu ? 'رخصت کا بٹن سب سے چھپا ہوا ہے' : 'The Leave button is hidden'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GText.micro(c.textMuted),
                  ),
                ]),
              ),
              _leaveSwitch(context, allowLeave),
            ]),
          ),
        ),
      ),
    );
  }

  /// Four equal tiles that always fit the width; tap = show only those students.
  Widget _phoneStats(BuildContext context,
      {required int present, required int late, required int leave, required int absent, required int replied, required int total}) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    Widget tile(String key, String label, int n, Color tone, IconData icon) {
      final on = _statusFilter == key;
      return Expanded(
        child: Material(
          color: on ? tone.withValues(alpha: 0.16) : c.surface,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _statusFilter = on ? 'all' : key),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: on ? tone : c.border, width: on ? 1.5 : 1),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(icon, size: 14, color: tone),
                  const SizedBox(width: 4),
                  Text('$n', style: GText.h3(c.textPrimary).copyWith(fontWeight: FontWeight.w800, height: 1.1)),
                ]),
                const SizedBox(height: 2),
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.micro(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
        ),
      );
    }

    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        tile('present', context.l.present, present, c.success, GIcons.checkCircle),
        const SizedBox(width: 6),
        tile('late', context.l.late, late, c.warning, GIcons.time),
        const SizedBox(width: 6),
        tile('leave', context.l.leave, leave, c.info, GIcons.event),
        const SizedBox(width: 6),
        tile('absent', context.l.absent, absent, c.danger, GIcons.cancel),
      ]),
      const SizedBox(height: 6),
      // Replies as one slim bar under the tiles.
      Row(children: [
        Icon(GIcons.whatsapp, size: 13, color: c.brand),
        const SizedBox(width: 6),
        Text(urdu ? 'جواب: $replied / $total' : 'Replied: $replied of $total', style: GText.caption(c.textSecondary)),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: total == 0 ? 0 : replied / total,
              minHeight: 5,
              backgroundColor: c.surfaceSunken,
              color: c.brand,
            ),
          ),
        ),
      ]),
    ]);
  }

  // ── Teacher's note (user, 2026-12-18) ─────────────────────────────────────────────
  // A short note for the parent about the day ("did well today", "needs revision"),
  // field `teacherNote` on the student's day entry, saved with the day like every mark.

  Future<void> _editTeacherNote(BuildContext context, String sId, String current) async {
    final urdu = context.isUrdu;
    final ctrl = TextEditingController(text: current);
    final result = await showDialog<String>(
      context: context,
      builder: (dCtx) => GmwfDialog(
        icon: Icons.edit_note_rounded,
        title: urdu ? 'والدین کے لیے نوٹ' : 'Note for the parent',
        subtitle: urdu ? 'آج کے بارے میں ایک مختصر بات' : 'One short line about today',
        maxWidth: 440,
        onClose: () => Navigator.of(dCtx).pop(),
        body: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          maxLength: 200,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            hintText: urdu ? 'مثلاً: آج سبق بہت اچھا سنایا' : 'e.g. Recited very well today',
          ),
        ),
        actions: [
          if (current.isNotEmpty)
            TextButton(
              onPressed: () => Navigator.of(dCtx).pop(''),
              child: Text(urdu ? 'نوٹ ہٹائیں' : 'Remove note'),
            ),
          FilledButton(
            onPressed: () => Navigator.of(dCtx).pop(ctrl.text.trim()),
            child: Text(urdu ? 'ٹھیک ہے' : 'Done'),
          ),
        ],
      ),
    );
    disposeAfterClose([ctrl]);
    if (result == null || result == current) return;
    _updateLocalSilent(sId, 'teacherNote', result.isEmpty ? null : result);
    _rebuild();
  }

  Widget _teacherNoteLine(BuildContext context, String sId, Map<String, dynamic> v, {required bool canEdit}) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final note = (v['teacherNote'] ?? '').toString().trim();
    return _line(
      context,
      urdu ? 'نوٹ' : 'Note',
      InkWell(
        borderRadius: BorderRadius.circular(Gr.r2),
        onTap: canEdit ? () => _editTeacherNote(context, sId, note) : null,
        child: Container(
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: note.isEmpty ? c.surface : c.brandSoft,
            borderRadius: BorderRadius.circular(Gr.r2),
            border: Border.all(color: note.isEmpty ? c.border : c.brand.withValues(alpha: 0.4)),
          ),
          child: Row(children: [
            Icon(note.isEmpty ? GIcons.add : GIcons.edit, size: 15, color: c.brand),
            const SizedBox(width: 6),
            Expanded(
              child: note.isEmpty
                  ? Text(urdu ? 'والدین کے لیے نوٹ لکھیں' : 'Add a note for the parent',
                      style: GText.caption(c.textMuted))
                  : MadrassaUrduAwareText(note, color: c.textPrimary, size: 12, bold: false),
            ),
          ]),
        ),
      ),
    );
  }

  // ── Student window (phone) ──────────────────────────────────────────────────────
  // Compact (user, 2026-12-18: "things have gotten way too big … make them all look in single
  // view"): one short line per item, label on the side, so a student's whole day fits on
  // one phone screen.

  /// One line of the window: a label on the side and its controls.
  Widget _line(BuildContext context, String label, Widget child, {Widget? trailing}) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        SizedBox(
          width: 74,
          child: Text(label, maxLines: 2, style: GText.micro(c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
        ),
        Expanded(child: child),
        if (trailing != null) ...[const SizedBox(width: 6), trailing],
      ]),
    );
  }

  /// A small choice button (40 px): icon + word, filled when chosen.
  Widget _pill(
    BuildContext context, {
    required String label,
    required IconData icon,
    required Color tone,
    required bool on,
    VoidCallback? onTap,
  }) {
    final c = context.comfort;
    final enabled = onTap != null || on;
    return Material(
      color: on ? tone : (onTap != null ? c.surface : c.surfaceSunken),
      borderRadius: BorderRadius.circular(Gr.r2),
      child: InkWell(
        borderRadius: BorderRadius.circular(Gr.r2),
        onTap: onTap,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Gr.r2),
            border: Border.all(color: on ? tone : c.border),
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(icon, size: 16, color: on ? c.onBrand : (enabled ? tone : c.textMuted)),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GText.caption(on ? c.onBrand : (enabled ? c.textPrimary : c.textMuted)).copyWith(fontWeight: FontWeight.w700),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _pills(List<Widget> items) => Row(children: [
        for (final (i, t) in items.indexed) ...[if (i > 0) const SizedBox(width: 6), Expanded(child: t)],
      ]);

  Widget _phoneEditor(
    BuildContext context,
    Map<String, dynamic> s, {
    required bool isPtmDay,
    required bool isReadOnly,
    required bool allowLeave,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final sId = (s['id'] ?? '').toString();
    final nazra = _DailyLogViewState._isNazraStudent(s, LocalStorageService.isMadrassaNazraOnly(_effectiveBranch));
    final canEdit = !isReadOnly;
    final v = _viewOf(sId);
    final rawAtt = v['attendance']?.toString();
    final att = rawAtt ?? '';
    final present = att == 'present';
    final pendingLeave = _DailyLogViewState._isPendingLeave(v);
    final late = v['isLate'] == true || v['timing'] == 'late';
    final arrival = v['arrivalTime']?.toString();
    final replied = v['parentReplied'] == true;
    final replyText = (v['parentReplyText'] ?? v['parentReplyMessage'])?.toString().trim() ?? '';
    final lines = _DailyLogViewState._asInt(v['sabakLines']);
    final sabakPara = _DailyLogViewState._asInt(v['sabakPara']);
    final total = MadrassaHifzProgress.of(s, studentId: sId);

    // The old editor card, only for its Ruku / Qaida fields and the time picker.
    final card = _StudentLogCard(
      student: s,
      logNotifier: ValueNotifier(v),
      isPtmDay: isPtmDay,
      isReadOnly: isReadOnly,
      branchId: _effectiveBranch,
      allowStudentLeave: allowLeave,
      editorRole: widget.editorRole,
      onUpdateLocal: _updateLocalSilent,
      onUpdateAttendance: _updateAttendanceSilent,
      onDecideLeave: _decideLeaveSilent,
      onUpdateSabak: _updateSabakLines,
      onPickPhoto: _pickAndUploadPhoto,
      onSendWhatsApp: _sendDailyWhatsApp,
      onShowCustomLines: _showCustomLinesDialog,
      buildParaDropdown: _buildParaDropdown,
      buildRatioDropdown: _buildRatioDropdown,
    );

    final rows = <Widget>[];
    Widget divider() => Divider(height: 10, color: c.border);

    // Leave request from the parent: answer first.
    if (pendingLeave) {
      final reason = (v['leaveReason'] ?? '').toString().trim();
      rows.add(Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.all(Gsp.sp2),
        decoration: BoxDecoration(
          color: _amber.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(Gr.r2),
          border: Border.all(color: _amber.withValues(alpha: 0.5)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(GIcons.notifications, size: 16, color: _amberText),
            const SizedBox(width: 6),
            Expanded(
              child: reason.isEmpty
                  ? Text(urdu ? 'والدین نے رخصت مانگی ہے' : 'The parent asked for leave',
                      style: GText.caption(_amberText).copyWith(fontWeight: FontWeight.w700))
                  : MadrassaUrduAwareText('${urdu ? 'رخصت' : 'Leave'}: $reason', color: _amberText, size: 12),
            ),
          ]),
          if (canEdit) ...[
            const SizedBox(height: 6),
            _pills([
              _pill(context,
                  label: urdu ? 'مسترد' : 'Decline',
                  icon: GIcons.cancel,
                  tone: c.danger,
                  on: false,
                  onTap: () => _decideLeaveSilent(sId, approve: false)),
              _pill(context,
                  label: urdu ? 'منظور' : 'Approve',
                  icon: GIcons.checkCircle,
                  tone: c.success,
                  on: true,
                  onTap: () => _decideLeaveSilent(sId, approve: true)),
            ]),
          ],
        ]),
      ));
    } else {
      final showLeave = allowLeave || att == 'leave';
      rows.add(_line(
        context,
        urdu ? 'حاضری' : 'Attendance',
        _pills([
          _pill(context,
              label: context.l.present,
              icon: GIcons.checkCircle,
              tone: c.success,
              on: present,
              onTap: canEdit && !present ? () => _updateAttendanceSilent(sId, 'present') : null),
          if (showLeave)
            _pill(context,
                label: context.l.leave,
                icon: GIcons.event,
                tone: c.info,
                on: att == 'leave',
                onTap: canEdit && allowLeave && att != 'leave' ? () => _updateAttendanceSilent(sId, 'leave') : null),
          _pill(context,
              label: context.l.absent,
              icon: GIcons.cancel,
              tone: c.danger,
              on: att == 'absent',
              onTap: canEdit && att != 'absent' ? () => _updateAttendanceSilent(sId, 'absent') : null),
        ]),
      ));
      if (present) {
        rows.add(_line(
          context,
          urdu ? 'وقت' : 'Arrival',
          _pills([
            _pill(context,
                label: urdu ? 'وقت پر' : 'On time',
                icon: GIcons.checkCircle,
                tone: c.success,
                on: !late,
                onTap: canEdit && late ? () => _toggleLate(sId, false, v) : null),
            _pill(context,
                label: late && arrival != null && arrival.isNotEmpty ? '${context.l.late} $arrival' : context.l.late,
                icon: GIcons.time,
                tone: c.warning,
                on: late,
                onTap: canEdit ? (late ? () => card._selectArrivalTime(context, sId, arrival) : () => _toggleLate(sId, true, v)) : null),
          ]),
        ));
        final isOvertime = MadrassaOvertimeRules.isOvertime(v);
        final overtimeReleased = MadrassaOvertimeRules.isReleased(v);
        rows.add(_line(
          context,
          urdu ? 'اوورٹائم' : 'Overtime',
          _pills([
            _pill(context,
                label: isOvertime
                    ? MadrassaOvertimeRules.shortBadge(v, urdu: urdu)
                    : (urdu ? 'اوورٹائم لگائیں' : 'Mark overtime'),
                icon: overtimeReleased ? GIcons.checkCircle : Icons.schedule_rounded,
                tone: isOvertime ? (overtimeReleased ? c.success : c.danger) : c.textSecondary,
                on: isOvertime,
                onTap: canEdit ? () => _editOvertime(sId, s, v) : null),
          ]),
        ));
      }
    }

    // Uniform + reply on one line.
    rows.add(_line(
      context,
      urdu ? 'جانچ' : 'Checks',
      _pills([
        _pill(context,
            label: context.l.uniform,
            icon: GIcons.clothes,
            tone: att == 'leave' ? c.info : c.success,
            on: att == 'leave' || v['uniform'] == true || v['uniform'] == 'leave',
            onTap: canEdit && present ? () => _updateLocalSilent(sId, 'uniform', !(v['uniform'] == true)) : null),
        _pill(context,
            label: urdu ? 'جواب' : 'Reply',
            icon: GIcons.whatsapp,
            tone: c.brand,
            on: replied,
            onTap: canEdit
                ? () {
                    _updateLocalSilent(sId, 'parentReplied', !replied);
                    if (!replied) _updateLocalSilent(sId, 'parentRepliedRequested', false);
                  }
                : null),
      ]),
    ));
    if (replyText.isNotEmpty) {
      rows.add(Padding(
        padding: const EdgeInsetsDirectional.only(start: 74, bottom: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(GIcons.whatsapp, size: 13, color: c.brand),
          const SizedBox(width: 4),
          Expanded(child: MadrassaUrduAwareText(replyText, color: c.textSecondary, size: 11, bold: false)),
        ]),
      ));
    }

    if (isPtmDay) {
      final claimed = v['ptmRequestStatus'] == 'claimed';
      rows.add(_line(
        context,
        claimed ? (urdu ? 'پی ٹی ایم (والدین کا دعویٰ)' : 'PTM (parent says came)') : context.l.ptm,
        _pills([
          _pill(context,
              label: urdu ? 'آئے' : 'Came',
              icon: GIcons.users,
              tone: c.success,
              on: v['ptm'] == true,
              onTap: canEdit
                  ? () {
                      _updateLocalSilent(sId, 'ptm', v['ptm'] == true ? null : true);
                      if (claimed) _updateLocalSilent(sId, 'ptmRequestStatus', 'approved');
                    }
                  : null),
          _pill(context,
              label: urdu ? 'نہیں آئے' : 'Missed',
              icon: GIcons.close,
              tone: c.danger,
              on: v['ptm'] == false,
              onTap: canEdit
                  ? () {
                      _updateLocalSilent(sId, 'ptm', v['ptm'] == false ? null : false);
                      if (claimed) _updateLocalSilent(sId, 'ptmRequestStatus', 'rejected');
                    }
                  : null),
        ]),
      ));
    }

    rows.add(_teacherNoteLine(context, sId, v, canEdit: canEdit));

    if (present) {
      rows.add(divider());
      Widget paraBox(String key) => SizedBox(
            width: 62,
            child: _buildParaDropdown(context, _DailyLogViewState._asInt(v[key]), canEdit, (val) => _updateLocalSilent(sId, key, val ?? 0)),
          );
      Widget small(String t) => Padding(
            padding: const EdgeInsetsDirectional.only(end: 4),
            child: Text(t, style: GText.micro(c.textMuted)),
          );

      // Sabak: para + lines.
      rows.add(_line(
        context,
        urdu ? 'سبق' : 'Sabak',
        Row(children: [
          small(urdu ? 'پارہ' : 'Para'),
          paraBox('sabakPara'),
          const SizedBox(width: 6),
          _miniIconButton(Icons.remove_rounded, canEdit && lines > 0 ? () => _updateSabakLines(sId, lines - 1) : null,
              tooltip: urdu ? 'ایک لائن کم' : 'One line less'),
          Expanded(
            child: InkWell(
              onTap: canEdit ? () => _showCustomLinesDialog(context, sId, lines) : null,
              borderRadius: BorderRadius.circular(Gr.r2),
              child: Container(
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(Gr.r2)),
                child: Text(urdu ? '$lines لائنیں' : '$lines ${lines == 1 ? 'line' : 'lines'}',
                    style: GText.label(c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
              ),
            ),
          ),
          _miniIconButton(GIcons.add, canEdit ? () => _updateSabakLines(sId, (lines + 1).clamp(0, 8640)) : null,
              tooltip: urdu ? 'ایک لائن زیادہ' : 'One line more'),
        ]),
      ));
      if (!nazra && total > 0 && sabakPara == 0) {
        rows.add(Padding(
          padding: const EdgeInsetsDirectional.only(start: 74),
          child: Text(MadrassaHifzProgress.paraLabel(total, urdu: urdu), style: GText.micro(c.textMuted)),
        ));
      }

      Widget paraRatio(String paraKey, String ratioKey) => Row(children: [
            small(urdu ? 'پارہ' : 'Para'),
            paraBox(paraKey),
            const SizedBox(width: 6),
            Expanded(
              child: _buildRatioDropdown(context, v[ratioKey]?.toString(), canEdit, (val) => _updateLocalSilent(sId, ratioKey, val ?? '-')),
            ),
          ]);

      if (nazra) {
        final rukuPara = _DailyLogViewState._asInt(v['rukuPara']);
        final qaidaDone = v['qaidaCompleted'] != false &&
            (s['qaidaCompleted'] == true || v['qaidaCompleted'] == true || v['qaidaSabak'] == 'completed');
        final qaida = v['qaidaSabak'] ?? (s['qaidaSabak'] == 'completed' ? '21' : s['qaidaSabak']);
        rows.add(const SizedBox(height: 4));
        rows.add(card._buildRukuField(context, sId, rukuPara, v['ruku']));
        rows.add(const SizedBox(height: 6));
        rows.add(card._buildQaidaField(context, sId, qaidaDone, qaida));
      } else {
        rows.add(_line(context, urdu ? 'سبقی' : 'Sabqi', paraRatio('sabkiPara', 'sabkiRatio')));
        rows.add(_line(context, urdu ? 'منزل' : 'Manzil', paraRatio('manzilPara', 'manzilRatio')));
      }
    } else if (!pendingLeave && att != 'leave') {
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          urdu ? 'سبق اور یونیفارم حاضر طالب علم کے لیے ہیں۔' : 'Lesson and uniform are for a present student.',
          textAlign: TextAlign.center,
          style: GText.micro(c.textMuted),
        ),
      ));
    }

    rows.add(divider());
    rows.add(Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        onPressed: () => _sendDailyWhatsApp(s, v),
        icon: Icon(GIcons.whatsapp, size: 16, color: c.success),
        label: Text(urdu ? 'آج کی رپورٹ واٹس ایپ پر' : "Today's report on WhatsApp"),
      ),
    ));

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: rows);
  }
}
