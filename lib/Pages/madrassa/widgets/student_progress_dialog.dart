import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../design/design_system.dart';
import '../../../services/image_upload_service.dart';
import '../madrassa_strings.dart';
import '../models/madrassa_hifz_progress.dart';
import 'madrassa_erp.dart';

class StudentProgressDialog extends StatefulWidget {
  final String studentName;
  final String? photoUrl;
  final String className;
  final String rollNumber;
  final DateTime? joinDate;
  final int totalLines;
  final int currentLines;
  final int prevHifzLines;
  final String percentage;
  final int? estimatedDays;
  final double? recentDailyRate;
  final bool? isNazra;
  final bool? qaidaCompleted;
  final String? qaidaSabak;
  final int? rukuPara;
  final dynamic ruku;

  const StudentProgressDialog({
    super.key,
    required this.studentName,
    this.photoUrl,
    required this.className,
    required this.rollNumber,
    this.joinDate,
    required this.totalLines,
    required this.currentLines,
    this.prevHifzLines = 0,
    required this.percentage,
    this.estimatedDays,
    this.recentDailyRate,
    this.isNazra,
    this.qaidaCompleted,
    this.qaidaSabak,
    this.rukuPara,
    this.ruku,
  });

  @override
  State<StudentProgressDialog> createState() => _StudentProgressDialogState();
}

class _StudentProgressDialogState extends State<StudentProgressDialog> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _progressAnim;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 600));

    final isNazra = widget.isNazra == true || widget.className.toLowerCase().contains('nazra') || widget.className.contains('ناظرہ');
    final isQComp = widget.qaidaCompleted == true || widget.qaidaSabak == 'completed';
    final int qLessonNum = int.tryParse(widget.qaidaSabak ?? '1') ?? 1;

    double progressVal = 0.0;
    if (isNazra) {
      progressVal = isQComp ? 1.0 : (qLessonNum / 21).clamp(0.0, 1.0);
    } else {
      final totalMemorized = widget.currentLines + widget.prevHifzLines;
      progressVal = widget.totalLines > 0 ? (totalMemorized / widget.totalLines).clamp(0.0, 1.0) : 0.0;
    }

    _progressAnim = Tween<double>(begin: 0, end: progressVal).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic),
    );
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _formatDays(int days) {
    final y = days ~/ 365;
    final rem = days % 365;
    final m = rem ~/ 30;
    final d = rem % 30;
    final parts = <String>[];
    if (y > 0) parts.add('$y yr${y > 1 ? 's' : ''}');
    if (m > 0) parts.add('$m mo');
    if (d > 0 || parts.isEmpty) parts.add('$d day${d != 1 ? 's' : ''}');
    return parts.join(' ');
  }

  String _timeWithOrg() {
    if (widget.joinDate == null) return '—';
    return _formatDays(DateTime.now().difference(widget.joinDate!).inDays);
  }

  Widget _avatar(BuildContext context) {
    final c = context.comfort;
    const size = 52.0;
    final name = widget.studentName;
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: c.brandSoft, shape: BoxShape.circle),
      child: (name.isEmpty || MadrassaErp.isUrduText(name))
          ? Icon(Icons.person_rounded, size: size * 0.55, color: c.brand)
          : Text(name.characters.first.toUpperCase(), style: GText.body1Bold(c.brand)),
    );
    final photoStr = widget.photoUrl?.trim();
    final bytes = ImageUploadService.decodeBase64ToBytes(photoStr);
    if (bytes != null) {
      return ClipOval(
          child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, cacheWidth: 160, errorBuilder: (_, _, _) => fallback));
    }
    if (photoStr != null && photoStr.startsWith('http')) {
      return ClipOval(
          child: Image.network(photoStr, width: size, height: size, fit: BoxFit.cover, cacheWidth: 160, errorBuilder: (_, _, _) => fallback));
    }
    return fallback;
  }

  Widget _pill(BuildContext context, IconData icon, String label, {Color? tone}) {
    final c = context.comfort;
    final color = tone ?? c.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: (tone ?? c.textMuted).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 4),
        Text(label, style: GText.caption(color).copyWith(fontFamilyFallback: const ['Noori'])),
      ]),
    );
  }

  /// A tinted notice row (icon · label · headline · note) on the sunken panel.
  Widget _notice(BuildContext context, {required IconData icon, required Color tone, required String label, required String headline, String? note}) {
    final c = context.comfort;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Color.alphaBlend(tone.withValues(alpha: 0.07), c.surfaceSunken),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tone.withValues(alpha: 0.30)),
      ),
      child: Row(children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
          child: Icon(icon, color: tone, size: 18),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: GText.caption(c.textMuted).copyWith(fontFamilyFallback: const ['Noori'])),
            const SizedBox(height: 2),
            Text(headline, style: GText.body2Bold(tone).copyWith(fontFamilyFallback: const ['Noori'])),
            if (note != null) ...[
              const SizedBox(height: 2),
              Text(note, style: GText.caption(c.textMuted).copyWith(fontSize: 11, fontFamilyFallback: const ['Noori'])),
            ],
          ]),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final totalMemorized = widget.currentLines + widget.prevHifzLines;
    final pct = widget.totalLines > 0 ? (totalMemorized / widget.totalLines * 100).clamp(0.0, 100.0) : 0.0;
    final remaining = (widget.totalLines - totalMemorized).clamp(0, widget.totalLines);

    final isNazra = widget.isNazra == true || widget.className.toLowerCase().contains('nazra') || widget.className.contains('ناظرہ');
    final isQComp = widget.qaidaCompleted == true || widget.qaidaSabak == 'completed';
    final qLesson = widget.qaidaSabak ?? '1';
    final int qLessonNum = int.tryParse(qLesson) ?? 1;
    final double qaidaPct = isQComp ? 100.0 : ((qLessonNum / 21) * 100).clamp(0.0, 100.0);

    final isHifz = !isNazra && (widget.className.toLowerCase().contains('hifz') || widget.className.contains('حفظ') || widget.className.isEmpty);
    final daysSinceJoin = widget.joinDate != null ? DateTime.now().difference(widget.joinDate!).inDays : 0;
    const int targetDays = 1095; // 3 years
    final int daysLeftIn3Years = targetDays - daysSinceJoin;
    final double linesPerDayRequired = daysLeftIn3Years > 0 ? remaining / daysLeftIn3Years : 0.0;
    final gaugeColor = isNazra && isQComp ? c.success : c.brand;
    final rate = (widget.recentDailyRate ?? 0.0).toStringAsFixed(1);

    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: c.border)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              // Title: photo · name · chips
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _avatar(context),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    MadrassaUrduAwareText(widget.studentName, color: c.textPrimary, size: 17),
                    const SizedBox(height: 6),
                    Wrap(spacing: 6, runSpacing: 4, children: [
                      _pill(context, isNazra ? Icons.auto_stories : Icons.school_outlined,
                          isNazra ? (urdu ? 'ناظرہ' : 'Nazra') : widget.className, tone: c.brand),
                      _pill(context, Icons.tag, 'Roll ${widget.rollNumber}'),
                      if (isNazra)
                        _pill(context, Icons.auto_stories_rounded, isQComp ? 'قاعدہ مکمل' : 'قاعدہ سبق $qLessonNum/21',
                            tone: isQComp ? c.success : c.info),
                      if (widget.joinDate != null)
                        _pill(context, Icons.calendar_today_outlined, 'Joined ${DateFormat('dd-MM-yyyy').format(widget.joinDate!)}'),
                    ]),
                  ]),
                ),
                IconButton(
                  tooltip: urdu ? 'بند کریں' : 'Close',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, size: 20, color: c.textMuted),
                ),
              ]),
              const SizedBox(height: 14),
              Divider(height: 1, color: c.border),
              const SizedBox(height: 14),

              // Gauge + bar
              Row(children: [
                AnimatedBuilder(
                  animation: _progressAnim,
                  builder: (_, _) => SizedBox(
                    width: 76,
                    height: 76,
                    child: CustomPaint(
                      painter: _ArcPainter(progress: _progressAnim.value, color: gaugeColor, bg: c.surfaceSunken),
                      child: Center(
                        child: Text(
                          isNazra ? (isQComp ? '100%' : '${qaidaPct.toStringAsFixed(0)}%') : '${pct.toStringAsFixed(1)}%',
                          style: GText.body2Bold(gaugeColor),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                      isNazra ? (urdu ? 'قاعدہ کی پیش رفت' : 'Qaida Progress') : 'Memorization Progress',
                      style: GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    AnimatedBuilder(
                      animation: _progressAnim,
                      builder: (_, _) => ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: _progressAnim.value,
                          minHeight: 8,
                          backgroundColor: c.surfaceSunken,
                          valueColor: AlwaysStoppedAnimation(gaugeColor),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(children: [
                      Expanded(
                        child: Text(
                          isNazra
                              ? (isQComp
                                  ? (urdu ? 'قاعدہ مکمل (21 اسباق)' : 'Qaida Completed (21 Lessons)')
                                  : (urdu ? 'سبق نمبر $qLessonNum / ۲۱ زیرِ تعلیم' : 'Lesson $qLessonNum of 21 in progress'))
                              : '$totalMemorized lines memorized · ${MadrassaHifzProgress.paraLabel(totalMemorized, urdu: urdu)}',
                          style: GText.caption(c.textSecondary),
                        ),
                      ),
                      Text(
                        isNazra
                            ? (isQComp ? '100%' : (urdu ? '${21 - qLessonNum} اسباق باقی' : '${21 - qLessonNum} left'))
                            : '$remaining left',
                        style: GText.caption(c.textMuted),
                      ),
                    ]),
                  ]),
                ),
              ]),
              const SizedBox(height: 14),

              // Figures
              Row(children: [
                if (isNazra) ...[
                  Expanded(
                    child: MadrassaMetric(
                      icon: Icons.auto_stories_rounded,
                      label: urdu ? 'قاعدہ اسباق' : 'Qaida Lessons',
                      value: isQComp ? '21 / 21' : '$qLessonNum / 21',
                      color: isQComp ? c.success : c.brand,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: MadrassaMetric(
                      icon: Icons.bookmark_added_rounded,
                      label: urdu ? 'ناظرہ کیفیت' : 'Nazra Status',
                      value: isQComp ? (urdu ? 'ناظرہ قرآن' : 'Nazra Quran') : (urdu ? 'قاعدہ جاری' : 'Qaida Active'),
                      color: c.info,
                    ),
                  ),
                ] else ...[
                  Expanded(
                    child: MadrassaMetric(icon: Icons.menu_book_rounded, label: 'Total Verses', value: '${widget.totalLines}', color: c.info),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: MadrassaMetric(icon: Icons.check_circle_outline, label: 'Memorized', value: '$totalMemorized', color: c.brand),
                  ),
                ],
                const SizedBox(width: 8),
                Expanded(
                  child: MadrassaMetric(icon: Icons.timelapse_rounded, label: 'Time with Org', value: _timeWithOrg(), color: c.warning),
                ),
              ]),
              const SizedBox(height: 12),

              // Estimate / stage
              if (isNazra)
                _notice(
                  context,
                  icon: isQComp ? Icons.verified_rounded : Icons.auto_stories_rounded,
                  tone: isQComp ? c.success : c.brand,
                  label: isQComp
                      ? (urdu ? 'قاعدہ مرحلہ: مکمل' : 'Qaida Stage: Completed')
                      : (urdu ? 'قاعدہ مرحلہ: جاری' : 'Qaida Stage: In Progress'),
                  headline: isQComp
                      ? (urdu ? 'قاعدہ مکمل — ناظرہ قرآن پاک جاری' : 'Qaida Completed — Reading Nazra Quran')
                      : (urdu ? 'سبق نمبر $qLessonNum / ۲۱ زیرِ تعلیم' : 'Lesson $qLessonNum of 21 active'),
                  note: isQComp
                      ? (widget.ruku != null && widget.ruku.toString().isNotEmpty && widget.ruku.toString() != '-'
                          ? (urdu
                              ? 'موجودہ رُكوع: پارہ ${widget.rukuPara ?? 1} • ${widget.ruku} رُكوع'
                              : 'Current Ruku: Para ${widget.rukuPara ?? 1} • Ruku ${widget.ruku}')
                          : (urdu ? 'طالب علم ناظرہ قرآن کی تلاوت کر رہا ہے' : 'Student has advanced to Nazra Quran reading.'))
                      : (urdu ? 'باقی اسباق: ${21 - qLessonNum} (کل 21 اسباق)' : '${21 - qLessonNum} lessons remaining out of 21'),
                )
              else
                _notice(
                  context,
                  icon: Icons.flag_rounded,
                  tone: widget.estimatedDays != null ? c.brand : c.warning,
                  label: 'Estimated Completion',
                  headline: widget.estimatedDays != null ? _formatDays(widget.estimatedDays!) : 'Not enough data yet',
                  note: widget.estimatedDays != null ? 'Based on daily memorization rate' : null,
                ),

              if (isHifz) ...[
                const SizedBox(height: 8),
                _notice(
                  context,
                  icon: Icons.insights_rounded,
                  tone: daysLeftIn3Years > 0 ? c.success : c.danger,
                  label: '3-Year Hifz Target (36 Months)',
                  headline: daysLeftIn3Years > 0
                      ? 'Requires min. ${linesPerDayRequired.toStringAsFixed(1)} lines/day to finish on time'
                      : 'Target completion timeframe exceeded (3 years passed)',
                  note: daysLeftIn3Years > 0
                      ? 'Target Time Left: ${_formatDays(daysLeftIn3Years)} • Current pace: $rate lines/day'
                      : 'Current pace: $rate lines/day',
                ),
              ],
              const SizedBox(height: 12),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 34)),
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(urdu ? 'بند کریں' : 'Close'),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// ── Circular arc progress painter ──
class _ArcPainter extends CustomPainter {
  final double progress;
  final Color color;
  final Color bg;
  const _ArcPainter({required this.progress, required this.color, required this.bg});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 5;
    const strokeW = 7.0;
    final bgPaint = Paint()
      ..color = bg
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeW
      ..strokeCap = StrokeCap.round;
    final fgPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeW
      ..strokeCap = StrokeCap.round;
    const start = -math.pi / 2;
    final sweep = 2 * math.pi * progress;
    canvas.drawCircle(center, radius, bgPaint);
    canvas.drawArc(Rect.fromCircle(center: center, radius: radius), start, sweep, false, fgPaint);
  }

  @override
  bool shouldRepaint(_ArcPainter old) => old.progress != progress || old.color != color || old.bg != bg;
}
