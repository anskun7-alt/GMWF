// Days actually given at the dispense desk: 1 / 2 / 3, starting at the doctor's days.
// Shown only where HQ switched "Dispenser can change days given" on (Branches management).
// Picking another number asks for a reason.

import 'package:flutter/material.dart';
import 'package:gmwf/services/stock/days_given.dart';
import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

class DaysGivenPicker extends StatelessWidget {
  final int prescribed;
  final int given;
  final String reason;
  final bool locked;
  final bool compact;

  /// New days + reason (reason '' when equal to the doctor's).
  final void Function(int days, String reason) onChanged;

  const DaysGivenPicker({
    super.key,
    required this.prescribed,
    required this.given,
    required this.reason,
    required this.onChanged,
    this.locked = false,
    this.compact = false,
  });

  Future<void> _pick(BuildContext context, int day) async {
    if (locked || day == given) return;
    if (day == prescribed) {
      onChanged(day, '');
      return;
    }
    final why = await askDaysGivenReason(context, prescribed: prescribed, given: day);
    if (why != null) onChanged(day, why);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final differs = given != prescribed;
    final fs = compact ? 12.0 : 13.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 4,
          children: [
            Text('Days given',
                style: TextStyle(fontSize: fs, fontWeight: FontWeight.w700, color: c.textPrimary)),
            const SizedBox(width: 10),
            for (var d = DaysGiven.minDays; d <= DaysGiven.maxDays; d++) ...[
              ChoiceChip(
                label: Text('$d day${d == 1 ? '' : 's'}'),
                selected: d == given,
                visualDensity: VisualDensity.compact,
                labelStyle: TextStyle(fontSize: fs - 0.5, fontWeight: FontWeight.w700),
                onSelected: locked ? null : (_) => _pick(context, d),
              ),
              const SizedBox(width: 6),
            ],
          ],
        ),
        if (differs) ...[
          const SizedBox(height: 4),
          Text(
            'Doctor wrote $prescribed. Reason: ${reason.isEmpty ? '—' : reason}',
            style: TextStyle(fontSize: fs - 1.5, color: c.warning, fontWeight: FontWeight.w600),
          ),
        ],
      ],
    );
  }
}

/// Asks why [given] days differ from the doctor's [prescribed]. Null = cancelled.
Future<String?> askDaysGivenReason(BuildContext context, {required int prescribed, required int given}) async {
  final other = TextEditingController();
  String? choice;
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
      final c = ctx.comfort;
      final text = choice == null
          ? ''
          : (choice == '__other' ? other.text.trim() : choice!);
      return GmwfDialog(
        icon: Icons.event_note_rounded,
        title: 'Giving $given day${given == 1 ? '' : 's'} of medicine',
        subtitle: 'The doctor wrote $prescribed. Stock will be taken for $given. Why?',
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final r in [...DaysGiven.reasons, '__other'])
                  ChoiceChip(
                    label: Text(r == '__other' ? 'Other' : r),
                    selected: choice == r,
                    onSelected: (_) => setLocal(() => choice = r),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (choice == '__other')
              TextField(
                controller: other,
                autofocus: true,
                decoration: const InputDecoration(hintText: 'Write the reason'),
                onChanged: (_) => setLocal(() {}),
              ),
            const SizedBox(height: 8),
            Text('Money at reception does not change.',
                style: TextStyle(fontSize: 12, color: c.textMuted)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          GmwfPrimaryButton(
            label: 'Give $given day${given == 1 ? '' : 's'}',
            onPressed: text.isEmpty ? null : () => Navigator.of(ctx).pop(text),
          ),
        ],
      );
    }),
  );
  disposeAfterClose([other]);
  return result;
}
