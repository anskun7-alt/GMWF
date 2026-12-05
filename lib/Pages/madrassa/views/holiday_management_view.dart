// lib/pages/madrassa/views/holiday_management_view.dart
//
// Madrassa holidays: one slim stats strip and a dense list (table rows on
// desktop, compact rows on phones). Add opens a small dialog; delete asks first.

import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:intl/intl.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import '../../../design/design_system.dart';
import '../madrassa_strings.dart';
import '../utils/madrassa_local_storage.dart';
import '../widgets/madrassa_erp.dart';

class HolidayManagementView extends StatefulWidget {
  final String branchId;
  const HolidayManagementView({super.key, required this.branchId});

  @override
  State<HolidayManagementView> createState() => _HolidayManagementViewState();
}

class _HolidayManagementViewState extends State<HolidayManagementView> {
  /// The UI font has no Urdu letters: Urdu under [child] falls back to Noori.
  static Widget _urduSafe(Widget child) => Builder(builder: (context) {
        final theme = Theme.of(context);
        return Theme(
          data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
          child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
        );
      });

  Future<void> _showAddHolidayDialog() async {
    final nameController = TextEditingController();
    DateTime? selectedDate;
    String? nameError;
    String? dateError;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setStateDialog) {
          final c = context.comfort;
          Widget label(String text) => Padding(
                padding: const EdgeInsetsDirectional.only(bottom: 6),
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: text, style: GText.label(c.textPrimary)),
                  TextSpan(text: ' *', style: GText.label(c.danger)),
                ])),
              );
          return _urduSafe(AlertDialog(
            backgroundColor: c.surface,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: c.border)),
            titlePadding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp5, Gsp.sp4, Gsp.sp5, 0),
            contentPadding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp5, Gsp.sp4, Gsp.sp5, Gsp.sp2),
            actionsPadding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp5, Gsp.sp2, Gsp.sp4, Gsp.sp4),
            title: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                  child: Icon(GIcons.event, color: c.brand, size: 17),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(context.t('Add Holiday'), style: GText.body1Bold(c.textPrimary))),
              ],
            ),
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  label(context.t('Holiday Name')),
                  TextField(
                    controller: nameController,
                    autofocus: true,
                    style: GText.body2(c.textPrimary),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: context.t('Enter holiday name (e.g. Eid-ul-Fitr)'),
                      hintStyle: GText.body2(c.textMuted),
                      errorText: nameError,
                      filled: true,
                      fillColor: c.surfaceSunken,
                      contentPadding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 10),
                      border: OutlineInputBorder(borderRadius: MadrassaErp.radius, borderSide: BorderSide(color: c.border)),
                      enabledBorder: OutlineInputBorder(borderRadius: MadrassaErp.radius, borderSide: BorderSide(color: c.border)),
                    ),
                    onChanged: (val) {
                      if (nameError != null) setStateDialog(() => nameError = null);
                    },
                  ),
                  const SizedBox(height: Gsp.sp3),
                  label(context.t('Holiday Date')),
                  InkWell(
                    borderRadius: MadrassaErp.radius,
                    onTap: () async {
                      final picked = await showGmwfDatePicker(
                        context: context,
                        initialDate: selectedDate ?? DateTime.now(),
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2030),
                      );
                      if (picked != null) {
                        setStateDialog(() {
                          selectedDate = picked;
                          dateError = null;
                        });
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 10),
                      decoration: BoxDecoration(
                        color: c.surfaceSunken,
                        border: Border.all(color: dateError != null ? c.danger : c.border),
                        borderRadius: MadrassaErp.radius,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              selectedDate == null ? context.t('Select Date') : DateFormat('EEE, dd-MM-yyyy').format(selectedDate!),
                              style: GText.body2(selectedDate == null ? c.textMuted : c.textPrimary),
                            ),
                          ),
                          Icon(GIcons.calendar, size: 16, color: c.brand),
                        ],
                      ),
                    ),
                  ),
                  if (dateError != null) ...[
                    const SizedBox(height: 4),
                    Text(dateError!, style: GText.caption(c.danger)),
                  ],
                ],
              ),
            ),
            actions: [
              OutlinedButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(context.t('Cancel')),
              ),
              FilledButton(
                onPressed: () async {
                  bool isValid = true;
                  if (nameController.text.trim().isEmpty) {
                    setStateDialog(() => nameError = context.t('Holiday name is required'));
                    isValid = false;
                  }
                  if (selectedDate == null) {
                    setStateDialog(() => dateError = context.t('Holiday date is required'));
                    isValid = false;
                  }

                  if (!isValid) {
                    AppToast.showSnackBar(
                      context,
                      SnackBar(
                        content: Text(
                          context.t('Please correct all validation errors to continue'),
                          style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                        ),
                        backgroundColor: c.danger,
                      ),
                    );
                    return;
                  }

                  final nav = Navigator.of(ctx);
                  await MadrassaLocalStorage.saveHolidayLocalAndSync(
                    branchId: widget.branchId,
                    name: nameController.text.trim(),
                    date: selectedDate!,
                  );
                  nav.pop();
                },
                child: Text(context.t('Add')),
              ),
            ],
          ));
        },
      ),
    );
  }

  Future<void> _confirmDelete(String holidayId, String name, String dateLabel) async {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => _urduSafe(AlertDialog(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: c.border)),
        title: Text(urdu ? 'چھٹی ہٹائیں؟' : 'Remove this holiday?', style: GText.body1Bold(c.textPrimary)),
        content: Text('$name · $dateLabel', style: GText.body2(c.textSecondary)),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: Text(context.t('Cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(urdu ? 'ہٹائیں' : 'Remove'),
          ),
        ],
      )),
    );
    if (ok == true) await _deleteHoliday(holidayId);
  }

  Future<void> _deleteHoliday(String holidayId) async {
    await MadrassaLocalStorage.deleteHolidayLocalAndSync(
      branchId: widget.branchId,
      holidayId: holidayId,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: c.textPrimary,
        elevation: 0,
        toolbarHeight: 48,
        titleSpacing: 0,
        shape: Border(bottom: BorderSide(color: c.border)),
        title: Text(urdu ? 'چھٹیاں' : 'Holidays', style: GText.body1Bold(c.textPrimary).copyWith(fontFamilyFallback: const ['Noori'])),
        actions: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: Gsp.sp3),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(0, 34),
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
              ),
              onPressed: _showAddHolidayDialog,
              icon: const Icon(GIcons.add, size: 16),
              label: Text(context.t('Add Holiday')),
            ),
          ),
        ],
      ),
      body: _urduSafe(StreamBuilder<List<Map<String, dynamic>>>(
        stream: MadrassaLocalStorage.streamHolidaysCached(widget.branchId),
        builder: (ctx, snapshot) {
          if (!snapshot.hasData) return Center(child: CircularProgressIndicator(color: c.brand));
          final holidays = snapshot.data!;

          final sortedHolidays = List<Map<String, dynamic>>.from(holidays)
            ..sort((a, b) {
              final da = a['date']?.toString() ?? a['id']?.toString() ?? '';
              final db = b['date']?.toString() ?? b['id']?.toString() ?? '';
              return da.compareTo(db);
            });

          final today = DateUtils.dateOnly(DateTime.now());
          DateTime? dateOf(Map<String, dynamic> h) {
            final s = h['date']?.toString() ?? h['id']?.toString() ?? '';
            return s.isEmpty ? null : DateTime.tryParse(s);
          }

          final upcoming = sortedHolidays.where((h) {
            final d = dateOf(h);
            return d != null && !DateUtils.dateOnly(d).isBefore(today);
          }).toList();
          final thisYear = sortedHolidays.where((h) => dateOf(h)?.year == today.year).length;
          final next = upcoming.isEmpty ? null : upcoming.first;

          final stats = [
            MadrassaErpStat(label: urdu ? 'کل چھٹیاں' : 'All holidays', value: '${sortedHolidays.length}', icon: GIcons.event),
            MadrassaErpStat(label: urdu ? 'اس سال' : 'This year', value: '$thisYear', icon: GIcons.calendar, color: c.info),
            MadrassaErpStat(label: urdu ? 'آنے والی' : 'Upcoming', value: '${upcoming.length}', icon: GIcons.time, color: c.success),
            MadrassaErpStat(
              label: urdu ? 'اگلی چھٹی' : 'Next holiday',
              value: next == null ? '—' : DateFormat('d MMM').format(dateOf(next)!),
              caption: next?['name']?.toString(),
              icon: GIcons.star,
              color: c.warning,
            ),
          ];

          final Widget list;
          if (sortedHolidays.isEmpty) {
            list = Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(GIcons.event, size: 36, color: c.textMuted),
                const SizedBox(height: Gsp.sp2),
                Text(urdu ? 'ابھی کوئی چھٹی شامل نہیں کی گئی۔' : 'No holidays added yet.', style: GText.body2(c.textMuted)),
                const SizedBox(height: Gsp.sp3),
                OutlinedButton.icon(
                  onPressed: _showAddHolidayDialog,
                  icon: const Icon(GIcons.add, size: 16),
                  label: Text(context.t('Add Holiday')),
                ),
              ]),
            );
          } else {
            list = ListView.separated(
              padding: EdgeInsets.zero,
              itemCount: sortedHolidays.length,
              separatorBuilder: (_, _) => Divider(height: 1, color: c.border),
              itemBuilder: (context, i) {
                final h = sortedHolidays[i];
                final name = h['name']?.toString() ?? 'Holiday';
                final dateStr = h['date']?.toString() ?? h['id']?.toString() ?? '';
                final parsedDate = dateStr.isNotEmpty ? DateTime.tryParse(dateStr) : null;
                final hId = h['id']?.toString() ?? '';
                final past = parsedDate != null && DateUtils.dateOnly(parsedDate).isBefore(today);
                return _row(context, name: name, date: parsedDate, rawDate: dateStr, past: past, narrow: narrow, onDelete: () {
                  _confirmDelete(hId, name, parsedDate != null ? DateFormat('dd-MM-yyyy').format(parsedDate) : dateStr);
                });
              },
            );
          }

          return Padding(
            padding: EdgeInsets.all(narrow ? Gsp.sp2 : Gsp.sp4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              MadrassaErpStatStrip(stats),
              const SizedBox(height: Gsp.sp3),
              Expanded(
                child: MadrassaErpCard(
                  title: urdu ? 'چھٹیوں کی فہرست' : 'Holiday list',
                  subtitle: urdu ? 'ان دنوں مدرسہ بند رہتا ہے' : 'The madrassa is closed on these days',
                  toolbar: narrow || sortedHolidays.isEmpty ? null : _header(context),
                  child: list,
                ),
              ),
            ]),
          );
        },
      )),
    );
  }

  static const double _dateW = 130;
  static const double _dayW = 120;
  static const double _statusW = 110;

  Widget _header(BuildContext context) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final style = GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w700);
    return Row(children: [
      SizedBox(width: _dateW, child: Text(urdu ? 'تاریخ' : 'Date', style: style)),
      SizedBox(width: _dayW, child: Text(urdu ? 'دن' : 'Day', style: style)),
      Expanded(child: Text(urdu ? 'نام' : 'Holiday', style: style)),
      SizedBox(width: _statusW, child: Text(urdu ? 'حالت' : 'Status', style: style)),
      const SizedBox(width: 40),
    ]);
  }

  Widget _statusPill(BuildContext context, bool past) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final tone = past ? c.textMuted : c.success;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
      child: Text(past ? (urdu ? 'گزر چکی' : 'Past') : (urdu ? 'آنے والی' : 'Upcoming'),
          style: GText.caption(tone).copyWith(fontWeight: FontWeight.w700)),
    );
  }

  Widget _row(
    BuildContext context, {
    required String name,
    required DateTime? date,
    required String rawDate,
    required bool past,
    required bool narrow,
    required VoidCallback onDelete,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final nameColor = past ? c.textSecondary : c.textPrimary;
    final deleteBtn = IconButton(
      tooltip: urdu ? 'ہٹائیں' : 'Remove',
      visualDensity: VisualDensity.compact,
      onPressed: onDelete,
      icon: Icon(GIcons.delete, size: 18, color: c.danger),
    );
    if (narrow) {
      return Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, 4, Gsp.sp1, 4),
        child: Row(children: [
          Container(
            width: 40,
            padding: const EdgeInsets.symmetric(vertical: 3),
            decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(8)),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(date == null ? '?' : '${date.day}', style: GText.body2Bold(nameColor)),
              Text(date == null ? '' : DateFormat('MMM').format(date), style: GText.caption(c.textMuted).copyWith(fontSize: 10)),
            ]),
          ),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              MadrassaUrduAwareText(name, color: nameColor, size: 13.5),
              Text(date == null ? rawDate : DateFormat('EEEE, yyyy').format(date),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
            ]),
          ),
          _statusPill(context, past),
          deleteBtn,
        ]),
      );
    }
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, 2, Gsp.sp1, 2),
      child: Row(children: [
        SizedBox(
          width: _dateW,
          child: Text(date == null ? rawDate : DateFormat('dd-MM-yyyy').format(date),
              style: GText.body2Bold(nameColor).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
        ),
        SizedBox(width: _dayW, child: Text(date == null ? '' : DateFormat('EEEE').format(date), style: GText.body2(c.textSecondary))),
        Expanded(child: MadrassaUrduAwareText(name, color: nameColor, size: 13.5)),
        SizedBox(width: _statusW, child: Align(alignment: AlignmentDirectional.centerStart, child: _statusPill(context, past))),
        SizedBox(width: 40, child: deleteBtn),
      ]),
    );
  }
}
