// lib/widgets/gmwf_empty_state.dart
//
// One empty state for the whole app (user, 2026-12-05: "we are missing visuals
// and illustrations … we rely more on text"): a brand illustration from
// gmwf_ui (`assets/illustrations/empty_*.png`), a short title, an optional
// line and an optional action. Thin wrapper over gmwf_ui's AppEmptyState so
// the look stays one; pick the picture by kind:
//
//   GmwfEmptyState(illustration: GEmptyIllustrationKind.people, title: 'No staff yet',
//       message: 'Add the first employee.', action: FilledButton(...))
//   GmwfEmptyState.search(title: 'Nothing matches', message: 'Clear the search or filters.')
//
// Kinds: inventory, people, finance, search, requests, notifications, kitchen,
// education, activity, general.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;

class GmwfEmptyState extends StatelessWidget {
  const GmwfEmptyState({
    super.key,
    required this.illustration,
    required this.title,
    this.message,
    this.action,
    this.compact = false,
  });

  /// "Nothing matches" after a search or filter.
  const GmwfEmptyState.search({
    super.key,
    this.title = 'Nothing matches',
    this.message = 'Try another search or clear the filters.',
    this.action,
    this.compact = false,
  }) : illustration = GEmptyIllustrationKind.search;

  final GEmptyIllustrationKind illustration;
  final String title;
  final String? message;
  final Widget? action;

  /// Smaller picture and padding, for panels and table areas.
  final bool compact;

  static IconData _iconFor(GEmptyIllustrationKind k) => switch (k) {
        GEmptyIllustrationKind.search => GIcons.searchOff,
        GEmptyIllustrationKind.notifications => GIcons.notifications,
        GEmptyIllustrationKind.inventory => GIcons.inventory,
        GEmptyIllustrationKind.finance => GIcons.money,
        GEmptyIllustrationKind.people => GIcons.users,
        GEmptyIllustrationKind.kitchen => GIcons.food,
        GEmptyIllustrationKind.education => GIcons.student,
        GEmptyIllustrationKind.activity => GIcons.history,
        _ => GIcons.inbox,
      };

  @override
  Widget build(BuildContext context) {
    return AppEmptyState(
      icon: _iconFor(illustration),
      illustration: illustration,
      title: title,
      subtitle: message,
      action: action,
      compact: compact,
    );
  }
}
