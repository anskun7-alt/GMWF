// One date picker, one date-range picker and one clock for the whole app (user, 2026-12-05:
// "this calendar is in the whole app along with the clock and manual date as well — redesign
// them according to the app and use the dd-mm-yyyy format always everywhere").
//
// Drop-in for Flutter's pickers: `showGmwfDatePicker`, `showGmwfDateRangePicker` and
// `showGmwfTimePicker` take the same named arguments as `showDatePicker`,
// `showDateRangePicker` and `showTimePicker` and return the same types, so a call site only
// changes the function name. Arguments that only shaped Flutter's own dialog (entry mode,
// builder, locale, icons …) are accepted and ignored: these dialogs always use the app's
// theme tokens and always show / accept dates as dd-mm-yyyy.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons, GText, Gsp;
import 'package:intl/intl.dart';

/// dd-mm-yyyy helpers.
class GmwfDates {
  GmwfDates._();

  static final DateFormat _dmy = DateFormat('dd-MM-yyyy');
  static final DateFormat _dayDmy = DateFormat('EEE, dd-MM-yyyy');

  /// 05-12-2026
  static String dmy(DateTime d) => _dmy.format(d);

  /// Sat, 05-12-2026
  static String dayDmy(DateTime d) => _dayDmy.format(d);

  /// Reads dd-mm-yyyy (also d-m-yyyy, dd/mm/yyyy, dd.mm.yyyy). Null when not a real date.
  static DateTime? parse(String text) {
    final m = RegExp(r'^\s*(\d{1,2})[-/. ](\d{1,2})[-/. ](\d{4})\s*$').firstMatch(text);
    if (m == null) return null;
    final d = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), y = int.parse(m.group(3)!);
    if (mo < 1 || mo > 12 || d < 1 || d > DateUtils.getDaysInMonth(y, mo)) return null;
    return DateTime(y, mo, d);
  }
}

/// Typing digits only gives dd-mm-yyyy ("05122026" → "05-12-2026").
class DayFirstDateInputFormatter extends TextInputFormatter {
  const DayFirstDateInputFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = newValue.text.replaceAll(RegExp(r'[^0-9]'), '');
    final limited = digits.length > 8 ? digits.substring(0, 8) : digits;
    final b = StringBuffer();
    for (var i = 0; i < limited.length; i++) {
      b.write(limited[i]);
      if ((i == 1 || i == 3) && i != limited.length - 1) b.write('-');
    }
    final t = b.toString();
    return TextEditingValue(text: t, selection: TextSelection.collapsed(offset: t.length));
  }
}

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

// ── Date ──────────────────────────────────────────────────────────────────────

/// The app's date picker (same arguments as [showDatePicker]).
Future<DateTime?> showGmwfDatePicker({
  required BuildContext context,
  DateTime? initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  DateTime? currentDate,
  DatePickerEntryMode initialEntryMode = DatePickerEntryMode.calendar,
  SelectableDayPredicate? selectableDayPredicate,
  String? helpText,
  String? cancelText,
  String? confirmText,
  Locale? locale,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  TextDirection? textDirection,
  TransitionBuilder? builder,
  DatePickerMode initialDatePickerMode = DatePickerMode.day,
  String? errorFormatText,
  String? errorInvalidText,
  String? fieldHintText,
  String? fieldLabelText,
  TextInputType? keyboardType,
  Offset? anchorPoint,
  ValueChanged<DatePickerEntryMode>? onDatePickerModeChange,
  Icon? switchToInputEntryModeIcon,
  Icon? switchToCalendarEntryModeIcon,
}) {
  return showDialog<DateTime>(
    context: context,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    anchorPoint: anchorPoint,
    builder: (_) => _GmwfDateDialog(
      initial: initialDate,
      first: _day(firstDate),
      last: _day(lastDate),
      today: _day(currentDate ?? DateTime.now()),
      selectable: selectableDayPredicate,
      title: helpText ?? 'Select date',
      cancelText: cancelText ?? 'Cancel',
      confirmText: confirmText ?? 'OK',
    ),
  );
}

/// The app's date-range picker (same arguments as [showDateRangePicker]).
Future<DateTimeRange?> showGmwfDateRangePicker({
  required BuildContext context,
  DateTimeRange? initialDateRange,
  required DateTime firstDate,
  required DateTime lastDate,
  DateTime? currentDate,
  DatePickerEntryMode initialEntryMode = DatePickerEntryMode.calendar,
  String? helpText,
  String? cancelText,
  String? confirmText,
  String? saveText,
  String? errorFormatText,
  String? errorInvalidText,
  String? errorInvalidRangeText,
  String? fieldStartHintText,
  String? fieldEndHintText,
  String? fieldStartLabelText,
  String? fieldEndLabelText,
  Locale? locale,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  TextDirection? textDirection,
  TransitionBuilder? builder,
  Offset? anchorPoint,
  TextInputType keyboardType = TextInputType.datetime,
  Icon? switchToInputEntryModeIcon,
  Icon? switchToCalendarEntryModeIcon,
  SelectableDayPredicate? selectableDayPredicate,
}) {
  return showDialog<DateTimeRange>(
    context: context,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    anchorPoint: anchorPoint,
    builder: (_) => _GmwfDateDialog(
      range: true,
      initialRange: initialDateRange,
      first: _day(firstDate),
      last: _day(lastDate),
      today: _day(currentDate ?? DateTime.now()),
      selectable: selectableDayPredicate,
      title: helpText ?? 'Select dates',
      cancelText: cancelText ?? 'Cancel',
      confirmText: saveText ?? confirmText ?? 'OK',
      startLabel: fieldStartLabelText ?? 'From',
      endLabel: fieldEndLabelText ?? 'To',
    ),
  );
}

class _GmwfDateDialog extends StatefulWidget {
  const _GmwfDateDialog({
    this.range = false,
    this.initial,
    this.initialRange,
    required this.first,
    required this.last,
    required this.today,
    this.selectable,
    required this.title,
    required this.cancelText,
    required this.confirmText,
    this.startLabel = 'From',
    this.endLabel = 'To',
  });

  final bool range;
  final DateTime? initial;
  final DateTimeRange? initialRange;
  final DateTime first, last, today;
  final SelectableDayPredicate? selectable;
  final String title, cancelText, confirmText, startLabel, endLabel;

  @override
  State<_GmwfDateDialog> createState() => _GmwfDateDialogState();
}

class _GmwfDateDialogState extends State<_GmwfDateDialog> {
  late DateTime _month;
  DateTime? _start; // single date, or range start
  DateTime? _end; // range end
  final _startText = TextEditingController();
  final _endText = TextEditingController();
  String? _startError, _endError;

  DateTime _clamp(DateTime d) => d.isBefore(widget.first) ? widget.first : (d.isAfter(widget.last) ? widget.last : d);

  @override
  void initState() {
    super.initState();
    if (widget.range) {
      _start = widget.initialRange == null ? null : _day(widget.initialRange!.start);
      _end = widget.initialRange == null ? null : _day(widget.initialRange!.end);
    } else {
      _start = widget.initial == null ? null : _day(widget.initial!);
    }
    _month = DateTime((_start ?? _clamp(widget.today)).year, (_start ?? _clamp(widget.today)).month);
    _syncText();
  }

  @override
  void dispose() {
    _startText.dispose();
    _endText.dispose();
    super.dispose();
  }

  void _syncText() {
    _startText.text = _start == null ? '' : GmwfDates.dmy(_start!);
    _endText.text = _end == null ? '' : GmwfDates.dmy(_end!);
    _startError = _endError = null;
  }

  bool _allowed(DateTime d) =>
      !d.isBefore(widget.first) && !d.isAfter(widget.last) && (widget.selectable?.call(d) ?? true);

  void _tap(DateTime d) {
    setState(() {
      if (!widget.range) {
        _start = d;
      } else if (_start == null || _end != null || d.isBefore(_start!)) {
        _start = d;
        _end = null;
      } else {
        _end = d;
      }
      _syncText();
    });
  }

  void _typed(String text, {required bool isEnd}) {
    if (text.length < 10) {
      setState(() => isEnd ? _endError = null : _startError = null);
      return;
    }
    final d = GmwfDates.parse(text);
    setState(() {
      final err = d == null ? 'Not a date (dd-mm-yyyy)' : (!_allowed(d) ? 'Outside the allowed dates' : null);
      if (isEnd) {
        _endError = err;
        if (err == null) _end = d;
      } else {
        _startError = err;
        if (err == null) _start = d;
      }
      if (err == null) _month = DateTime(d!.year, d.month);
    });
  }

  void _quick(DateTime a, [DateTime? b]) {
    setState(() {
      _start = _clamp(a);
      _end = b == null ? null : _clamp(b);
      _month = DateTime(_start!.year, _start!.month);
      _syncText();
    });
  }

  bool get _canConfirm {
    if (!widget.range) return _start != null && _startError == null;
    return _start != null && _end != null && !_end!.isBefore(_start!) && _startError == null && _endError == null;
  }

  void _confirm() {
    if (!_canConfirm) return;
    Navigator.of(context).pop(widget.range ? DateTimeRange(start: _start!, end: _end!) : _start);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final t = widget.today;
    final quick = <(String, VoidCallback)>[
      if (!widget.range) ...[
        if (_allowed(t)) ('Today', () => _quick(t)),
        if (_allowed(t.subtract(const Duration(days: 1)))) ('Yesterday', () => _quick(t.subtract(const Duration(days: 1)))),
        if (_allowed(t.add(const Duration(days: 1)))) ('Tomorrow', () => _quick(t.add(const Duration(days: 1)))),
      ] else ...[
        ('Today', () => _quick(t, t)),
        ('Last 7 days', () => _quick(t.subtract(const Duration(days: 6)), t)),
        ('This month', () => _quick(DateTime(t.year, t.month, 1), DateTime(t.year, t.month, DateUtils.getDaysInMonth(t.year, t.month)))),
        ('Last month', () => _quick(DateTime(t.year, t.month - 1, 1), DateTime(t.year, t.month, 0))),
      ],
    ];

    final days = (_start != null && _end != null) ? _end!.difference(_start!).inDays + 1 : 0;
    final summary = widget.range
        ? (_start == null
            ? 'Pick the first day'
            : _end == null
                ? 'Now pick the last day'
                : '$days day${days == 1 ? '' : 's'} · ${DateFormat('EEE').format(_start!)} to ${DateFormat('EEE').format(_end!)}')
        : (_start == null ? 'No date picked' : DateFormat('EEEE').format(_start!));

    return Dialog(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.range ? 420 : 380),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Icon(GIcons.calendar, size: 18, color: c.brand),
                const SizedBox(width: 8),
                Expanded(child: Text(widget.title, style: GText.h3(c.textPrimary))),
              ]),
              const SizedBox(height: 12),
              // Typed dates (dd-mm-yyyy), always visible.
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: _field(c, _startText, widget.range ? widget.startLabel : 'Date', _startError, isEnd: false)),
                if (widget.range) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 14, left: 8, right: 8),
                    child: Icon(GIcons.forward, size: 16, color: c.textMuted),
                  ),
                  Expanded(child: _field(c, _endText, widget.endLabel, _endError, isEnd: true)),
                ],
              ]),
              const SizedBox(height: 4),
              Text(summary, style: GText.caption(c.textMuted)),
              if (quick.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final q in quick)
                    ActionChip(
                      label: Text(q.$1),
                      onPressed: q.$2,
                      visualDensity: VisualDensity.compact,
                      side: BorderSide(color: c.border),
                      backgroundColor: c.surfaceSunken,
                      labelStyle: GText.caption(c.textPrimary),
                    ),
                ]),
              ],
              const SizedBox(height: 12),
              GmwfMonthGrid(
                month: _month,
                onMonth: (m) => setState(() => _month = m),
                first: widget.first,
                last: widget.last,
                today: widget.today,
                start: _start,
                end: widget.range ? _end : null,
                range: widget.range,
                selectable: widget.selectable,
                onTap: _tap,
              ),
              const SizedBox(height: 12),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(widget.cancelText)),
                const SizedBox(width: 8),
                FilledButton(onPressed: _canConfirm ? _confirm : null, child: Text(widget.confirmText)),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _field(GComfortColors c, TextEditingController ctl, String label, String? error, {required bool isEnd}) {
    return TextField(
      controller: ctl,
      keyboardType: TextInputType.number,
      inputFormatters: const [DayFirstDateInputFormatter()],
      onChanged: (v) => _typed(v, isEnd: isEnd),
      onSubmitted: (_) => _confirm(),
      style: GText.body1Bold(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      decoration: InputDecoration(
        isDense: true,
        labelText: label,
        hintText: 'dd-mm-yyyy',
        errorText: error,
        errorMaxLines: 2,
      ),
    );
  }
}

/// How one day looks in a status calendar ([GmwfMonthGrid.dayLook]): a soft fill, a small
/// status dot under the number and an optional tiny corner icon. The colours should also be
/// explained by a visible legend next to the grid.
@immutable
class GmwfDayLook {
  const GmwfDayLook({
    this.fill,
    this.border,
    this.foreground,
    this.dot,
    this.badge,
    this.badgeColor,
    this.tooltip,
    this.status,
    this.faded = false,
  });

  /// Soft cell background (null = none).
  final Color? fill;

  /// Thin cell outline (null = none).
  final Color? border;

  /// Colour of the day number (null = the grid's default: Sundays tinted).
  final Color? foreground;

  /// Small status dot under the number.
  final Color? dot;

  /// Tiny icon in the top corner (e.g. a meeting day) and its colour.
  final IconData? badge;
  final Color? badgeColor;

  /// Extra detail on long-press / hover (never the only place the meaning is shown).
  final String? tooltip;

  /// Status word for screen readers ("Present", "Holiday" …).
  final String? status;

  /// Greyed out (e.g. before the student joined).
  final bool faded;
}

/// A Monday-first month grid in the app's look: Sundays tinted, today outlined, the picked day
/// (or range) filled. Used by the pickers and by screens that show a month inline.
///
/// Status calendars pass [dayLook]: each day gets its own fill / dot / corner icon, the picked
/// day keeps its colours and gets a thick outline instead of a solid fill, and today's number
/// sits in a filled circle. [showHeader] false hides the month / year row (the screen has its
/// own month buttons), [weekdayLabels] replaces Mon…Sun (e.g. Urdu, Monday first) and
/// [maxCellHeight] keeps the day boxes from growing tall on wide screens.
class GmwfMonthGrid extends StatelessWidget {
  const GmwfMonthGrid({
    super.key,
    required this.month,
    required this.onMonth,
    required this.first,
    required this.last,
    required this.today,
    this.start,
    this.end,
    this.range = false,
    this.selectable,
    required this.onTap,
    this.dayMarker,
    this.dayLook,
    this.showHeader = true,
    this.weekdayLabels,
    this.maxCellHeight,
  });

  final DateTime month, first, last, today;
  final ValueChanged<DateTime> onMonth;
  final DateTime? start, end;
  final bool range;
  final SelectableDayPredicate? selectable;
  final ValueChanged<DateTime> onTap;

  /// Optional small colour dot under a day (e.g. a holiday).
  final Color? Function(DateTime day)? dayMarker;

  /// Optional per-day status look (status calendars). Null for a day = plain day.
  final GmwfDayLook? Function(DateTime day)? dayLook;

  /// False hides the month / year row with its arrows.
  final bool showHeader;

  /// Seven weekday labels, Monday first (default Mon … Sun).
  final List<String>? weekdayLabels;

  /// Day boxes are square up to this height, then stay this tall (null = the picker's fixed
  /// proportions).
  final double? maxCellHeight;

  static final RegExp _arabicScript = RegExp(r'[؀-ۿ]');

  Widget _weekday(GComfortColors c, String label, bool sunday) {
    final color = sunday ? c.warning : c.textMuted;
    final style = _arabicScript.hasMatch(label)
        ? GText.urdu(color, size: 11, weight: FontWeight.w600).copyWith(height: 1.4)
        : GText.micro(color).copyWith(fontWeight: FontWeight.w600);
    return Center(child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, style: style)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final firstMonth = DateTime(first.year, first.month);
    final lastMonth = DateTime(last.year, last.month);
    final canPrev = DateTime(month.year, month.month - 1).compareTo(firstMonth) >= 0;
    final canNext = DateTime(month.year, month.month + 1).compareTo(lastMonth) <= 0;
    final days = DateUtils.getDaysInMonth(month.year, month.month);
    final lead = DateTime(month.year, month.month, 1).weekday - 1; // Monday first
    final labels = (weekdayLabels != null && weekdayLabels!.length == 7)
        ? weekdayLabels!
        : const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final dayCells = <Widget>[
      for (var i = 0; i < lead; i++) const SizedBox.shrink(),
      for (var d = 1; d <= days; d++) _dayCell(c, DateTime(month.year, month.month, d)),
    ];

    final Widget grid;
    if (maxCellHeight == null) {
      grid = GridView.count(
        crossAxisCount: 7,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 2,
        crossAxisSpacing: 2,
        childAspectRatio: 1.15,
        children: [
          for (var i = 0; i < 7; i++) _weekday(c, labels[i], i == 6),
          ...dayCells,
        ],
      );
    } else {
      const gap = 4.0;
      grid = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          height: 22,
          child: Row(children: [
            for (var i = 0; i < 7; i++) ...[
              if (i > 0) const SizedBox(width: gap),
              Expanded(child: _weekday(c, labels[i], i == 6)),
            ],
          ]),
        ),
        const SizedBox(height: 4),
        LayoutBuilder(builder: (context, box) {
          final cellW = math.max(0.0, (box.maxWidth - gap * 6) / 7);
          final cellH = cellW.clamp(28.0, math.max(28.0, maxCellHeight!)).toDouble();
          return GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7,
              mainAxisSpacing: gap,
              crossAxisSpacing: gap,
              mainAxisExtent: cellH,
            ),
            itemCount: dayCells.length,
            itemBuilder: (_, i) => dayCells[i],
          );
        }),
      ]);
    }

    final years = [for (var y = first.year; y <= last.year; y++) y];
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (showHeader) ...[
      Row(children: [
        PopupMenuButton<int>(
          tooltip: 'Pick month',
          onSelected: (m) => onMonth(DateTime(month.year, m)),
          itemBuilder: (_) => [
            for (var m = 1; m <= 12; m++)
              PopupMenuItem(value: m, height: 36, child: Text(DateFormat('MMMM').format(DateTime(2000, m)))),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(DateFormat('MMMM').format(month), style: GText.body1Bold(c.textPrimary)),
              Icon(GIcons.chevronDown, size: 18, color: c.textMuted),
            ]),
          ),
        ),
        if (years.length > 1)
          PopupMenuButton<int>(
            tooltip: 'Pick year',
            onSelected: (y) => onMonth(DateTime(y, month.month)),
            itemBuilder: (_) => [
              for (final y in years.reversed) PopupMenuItem(value: y, height: 36, child: Text('$y')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('${month.year}', style: GText.body1Bold(c.textPrimary)),
                Icon(GIcons.chevronDown, size: 18, color: c.textMuted),
              ]),
            ),
          )
        else
          Text('${month.year}', style: GText.body1Bold(c.textPrimary)),
        const Spacer(),
        IconButton(
          tooltip: 'Previous month',
          visualDensity: VisualDensity.compact,
          onPressed: canPrev ? () => onMonth(DateTime(month.year, month.month - 1)) : null,
          icon: const Icon(GIcons.back, size: 18),
        ),
        IconButton(
          tooltip: 'Next month',
          visualDensity: VisualDensity.compact,
          onPressed: canNext ? () => onMonth(DateTime(month.year, month.month + 1)) : null,
          icon: const Icon(GIcons.forward, size: 18),
        ),
      ]),
      const SizedBox(height: 4),
      ],
      grid,
    ]);
  }

  Widget _dayCell(GComfortColors c, DateTime d) {
    final enabled = !d.isBefore(first) && !d.isAfter(last) && (selectable?.call(d) ?? true);
    final isStart = start != null && DateUtils.isSameDay(d, start);
    final isEnd = end != null && DateUtils.isSameDay(d, end);
    final inRange = range && start != null && end != null && d.isAfter(start!) && d.isBefore(end!);
    final picked = isStart || isEnd;
    final isToday = DateUtils.isSameDay(d, today);
    if (dayLook != null) {
      return _lookCell(c, d, dayLook!(d) ?? const GmwfDayLook(), enabled: enabled, picked: picked || inRange, isToday: isToday);
    }
    final sunday = d.weekday == DateTime.sunday;
    final marker = dayMarker?.call(d);
    final fg = !enabled
        ? c.textMuted.withValues(alpha: 0.45)
        : picked
            ? c.onBrand
            : sunday
                ? c.warning
                : c.textPrimary;
    return Semantics(
      button: enabled,
      selected: picked,
      label: GmwfDates.dayDmy(d),
      child: InkWell(
        onTap: enabled ? () => onTap(d) : null,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          decoration: BoxDecoration(
            color: picked ? c.brand : (inRange ? c.brand.withValues(alpha: 0.14) : null),
            borderRadius: BorderRadius.circular(8),
            border: isToday && !picked ? Border.all(color: c.brand, width: 1.2) : null,
          ),
          child: Stack(alignment: Alignment.center, children: [
            Text(
              '${d.day}',
              style: GText.body2(fg).copyWith(
                fontWeight: picked || isToday ? FontWeight.w700 : FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            if (marker != null)
              Positioned(
                bottom: 3,
                child: Container(width: 4, height: 4, decoration: BoxDecoration(color: marker, shape: BoxShape.circle)),
              ),
          ]),
        ),
      ),
    );
  }

  /// A status-calendar day ([dayLook]): soft fill + dot; picked = thick outline (the status
  /// colour stays visible); today = number in a filled circle.
  Widget _lookCell(GComfortColors c, DateTime d, GmwfDayLook look,
      {required bool enabled, required bool picked, required bool isToday}) {
    final sunday = d.weekday == DateTime.sunday;
    final fg = look.faded
        ? c.textMuted.withValues(alpha: 0.45)
        : (look.foreground ?? (sunday ? c.warning : c.textPrimary));
    final number = Text(
      '${d.day}',
      style: GText.body2(isToday ? c.onBrand : fg).copyWith(
        fontWeight: picked || isToday ? FontWeight.w700 : FontWeight.w500,
        fontFeatures: const [FontFeature.tabularFigures()],
        height: 1.0,
      ),
    );
    final border = picked
        ? Border.all(color: c.brand, width: 2)
        : (look.border != null ? Border.all(color: look.border!) : null);
    final status = look.status;
    final cell = Semantics(
      button: enabled,
      selected: picked,
      label: status == null || status.isEmpty ? GmwfDates.dayDmy(d) : '${GmwfDates.dayDmy(d)}, $status',
      child: InkWell(
        onTap: enabled ? () => onTap(d) : null,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          decoration: BoxDecoration(color: look.fill, borderRadius: BorderRadius.circular(8), border: border),
          child: Stack(alignment: Alignment.center, children: [
            if (isToday)
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: c.brand, shape: BoxShape.circle),
                child: number,
              )
            else
              number,
            if (look.dot != null)
              Positioned(
                bottom: 3,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: look.dot,
                    shape: BoxShape.circle,
                    border: isToday ? Border.all(color: c.surface, width: 1) : null,
                  ),
                ),
              ),
            if (look.badge != null)
              PositionedDirectional(top: 2, end: 2, child: Icon(look.badge, size: 11, color: look.badgeColor ?? fg)),
          ]),
        ),
      ),
    );
    final tip = look.tooltip;
    return tip == null || tip.isEmpty ? cell : Tooltip(message: tip, child: cell);
  }
}

// ── Time ──────────────────────────────────────────────────────────────────────

/// The app's clock (same arguments as [showTimePicker]): hour and minute typed or stepped,
/// AM / PM, and "Now".
Future<TimeOfDay?> showGmwfTimePicker({
  required BuildContext context,
  required TimeOfDay initialTime,
  TransitionBuilder? builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useRootNavigator = true,
  TimePickerEntryMode initialEntryMode = TimePickerEntryMode.dial,
  String? cancelText,
  String? confirmText,
  String? helpText,
  String? errorInvalidText,
  String? hourLabelText,
  String? minuteLabelText,
  RouteSettings? routeSettings,
  EntryModeChangeCallback? onEntryModeChanged,
  Offset? anchorPoint,
  Orientation? orientation,
  Icon? switchToInputEntryModeIcon,
  Icon? switchToTimerEntryModeIcon,
}) {
  return showDialog<TimeOfDay>(
    context: context,
    barrierDismissible: barrierDismissible,
    barrierColor: barrierColor,
    barrierLabel: barrierLabel,
    useRootNavigator: useRootNavigator,
    routeSettings: routeSettings,
    anchorPoint: anchorPoint,
    builder: (_) => _GmwfTimeDialog(
      initial: initialTime,
      title: helpText ?? 'Select time',
      cancelText: cancelText ?? 'Cancel',
      confirmText: confirmText ?? 'OK',
    ),
  );
}

class _GmwfTimeDialog extends StatefulWidget {
  const _GmwfTimeDialog({required this.initial, required this.title, required this.cancelText, required this.confirmText});

  final TimeOfDay initial;
  final String title, cancelText, confirmText;

  @override
  State<_GmwfTimeDialog> createState() => _GmwfTimeDialogState();
}

class _GmwfTimeDialogState extends State<_GmwfTimeDialog> {
  late int _h12; // 1..12
  late int _m; // 0..59
  late bool _pm;
  final _hText = TextEditingController();
  final _mText = TextEditingController();

  @override
  void initState() {
    super.initState();
    _set(widget.initial);
  }

  @override
  void dispose() {
    _hText.dispose();
    _mText.dispose();
    super.dispose();
  }

  void _set(TimeOfDay t) {
    _pm = t.hour >= 12;
    _h12 = t.hourOfPeriod == 0 ? 12 : t.hourOfPeriod;
    _m = t.minute;
    _hText.text = _h12.toString().padLeft(2, '0');
    _mText.text = _m.toString().padLeft(2, '0');
  }

  TimeOfDay get _value => TimeOfDay(hour: (_h12 % 12) + (_pm ? 12 : 0), minute: _m);

  void _stepHour(int by) => setState(() {
        var h24 = (_value.hour + by) % 24;
        if (h24 < 0) h24 += 24;
        _set(TimeOfDay(hour: h24, minute: _m));
      });

  void _stepMinute(int by) => setState(() {
        var total = _value.hour * 60 + _m + by;
        total %= 24 * 60;
        if (total < 0) total += 24 * 60;
        _set(TimeOfDay(hour: total ~/ 60, minute: total % 60));
      });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    Widget unit(TextEditingController ctl, String label, int max, ValueChanged<int> onValue, VoidCallback up, VoidCallback down) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        IconButton(onPressed: up, icon: Icon(Icons.keyboard_arrow_up_rounded, color: c.textSecondary), tooltip: '$label +'),
        SizedBox(
          width: 84,
          child: TextField(
            controller: ctl,
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(2)],
            style: GText.statLg(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: c.surfaceSunken,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: c.border)),
            ),
            onChanged: (v) {
              final n = int.tryParse(v);
              if (n != null && n <= max) onValue(n);
            },
            onSubmitted: (_) => Navigator.of(context).pop(_value),
          ),
        ),
        IconButton(onPressed: down, icon: Icon(Icons.keyboard_arrow_down_rounded, color: c.textSecondary), tooltip: '$label −'),
        Text(label, style: GText.caption(c.textMuted)),
      ]);
    }

    return Dialog(
      backgroundColor: c.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(GIcons.time, size: 18, color: c.brand),
              const SizedBox(width: 8),
              Expanded(child: Text(widget.title, style: GText.h3(c.textPrimary))),
              TextButton(onPressed: () => setState(() => _set(TimeOfDay.now())), child: const Text('Now')),
            ]),
            const SizedBox(height: Gsp.sp2),
            Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.center, children: [
              unit(_hText, 'Hour', 12, (n) => setState(() => _h12 = n == 0 ? 12 : n), () => _stepHour(1), () => _stepHour(-1)),
              Padding(
                padding: const EdgeInsets.only(bottom: 22, left: 6, right: 6),
                child: Text(':', style: GText.statLg(c.textMuted)),
              ),
              unit(_mText, 'Minute', 59, (n) => setState(() => _m = n), () => _stepMinute(1), () => _stepMinute(-1)),
              const SizedBox(width: 12),
              Padding(
                padding: const EdgeInsets.only(bottom: 22),
                child: ToggleButtons(
                  direction: Axis.vertical,
                  isSelected: [!_pm, _pm],
                  onPressed: (i) => setState(() => _pm = i == 1),
                  borderRadius: BorderRadius.circular(10),
                  constraints: const BoxConstraints(minWidth: 52, minHeight: 36),
                  children: const [Text('AM'), Text('PM')],
                ),
              ),
            ]),
            const SizedBox(height: Gsp.sp2),
            Wrap(spacing: 6, alignment: WrapAlignment.center, children: [
              for (final q in const [-15, -5, 5, 15])
                ActionChip(
                  label: Text('${q > 0 ? '+' : '−'}${q.abs()} min'),
                  visualDensity: VisualDensity.compact,
                  side: BorderSide(color: c.border),
                  backgroundColor: c.surfaceSunken,
                  labelStyle: GText.caption(c.textPrimary),
                  onPressed: () => _stepMinute(q),
                ),
            ]),
            const SizedBox(height: Gsp.sp3),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(widget.cancelText)),
              const SizedBox(width: 8),
              FilledButton(onPressed: () => Navigator.of(context).pop(_value), child: Text(widget.confirmText)),
            ]),
          ]),
        ),
      ),
    );
  }
}
