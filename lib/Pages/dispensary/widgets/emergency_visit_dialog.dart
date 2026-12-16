// Why a patient who still has medicine needs a full new visit (user, 2026-12-16: only for an
// emergency, for example an allergic reaction to the medicine). The doctor sees the reason.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../utils/dispose_after_close.dart';
import '../../../widgets/gmwf_dialog.dart';

const emergencyReasons = ['Allergic reaction to the medicine', 'Much worse than before', 'Accident or injury'];

/// The reason, or null when closed.
Future<String?> askEmergencyReason(BuildContext context, {required String patient, bool noApproval = false}) async {
  final other = TextEditingController();
  String? picked;
  final reason = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      final c = ctx.comfort;
      final text = other.text.trim().isNotEmpty ? other.text.trim() : picked;
      return GmwfDialog(
        icon: Icons.emergency_rounded,
        tone: c.danger,
        title: 'Emergency: new visit',
        subtitle: patient,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(noApproval ? 'What happened? It is written down with the visit.' : 'What happened? The doctor decides after reading this.', style: GText.body2(c.textPrimary)),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final r in emergencyReasons)
                ChoiceChip(label: Text(r), selected: picked == r, onSelected: (_) => set(() => picked = r)),
            ]),
            const SizedBox(height: 12),
            TextField(
              controller: other,
              maxLines: 2,
              onChanged: (_) => set(() {}),
              decoration: const InputDecoration(labelText: 'Something else', border: OutlineInputBorder(), isDense: true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          GmwfPrimaryButton(
            label: noApproval ? 'Allow new visit' : 'Ask the doctor',
            danger: true,
            onPressed: text == null ? null : () => Navigator.pop(ctx, text),
          ),
        ],
      );
    }),
  );
  disposeAfterClose([other]);
  return reason;
}
