// The same "injection only" line on reception, the doctor's panel, Edit Prescription and the
// dispenser.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../../../services/injection_visit.dart';

class InjectionVisitNote extends StatelessWidget {
  /// The token, or the block it will be made from.
  final Map source;
  const InjectionVisitNote(this.source, {super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.warningBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.warning.withValues(alpha: 0.5)),
      ),
      child: Row(children: [
        Icon(Icons.vaccines_rounded, size: 18, color: c.warning),
        const SizedBox(width: 8),
        Expanded(
          child: Text.rich(
            TextSpan(children: [
              const TextSpan(text: 'Injection only. ', style: TextStyle(fontWeight: FontWeight.w800)),
              TextSpan(text: '${InjectionVisit.takenText(source)} ${InjectionVisit.rule}'),
            ]),
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.textPrimary),
          ),
        ),
      ]),
    );
  }
}
