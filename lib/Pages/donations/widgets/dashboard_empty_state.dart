// lib/pages/donations/widgets/dashboard_empty_state.dart
//
// Empty result of the donations table. Restyled 2026-12-02 to the Office ERP
// look: quiet illustration, theme colours only (context.comfort), the one
// primary action as a FilledButton (Clear All Filters / Record First Donation).

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import '../donations_shared.dart';
import '../../../widgets/gmwf_empty_state.dart';

class DashboardEmptyState extends StatelessWidget {
  final DonationCategory selectedCategory;
  final DonationSubtype? selectedSubtype;
  final GmwfSubCategory? selectedGmwfSub;
  final bool isSearchActive;
  final String paymentMethodFilter;
  final double? minAmount;
  final double? maxAmount;
  final VoidCallback onClearFilters;
  final VoidCallback onAddTap;

  /// Any other filter that can hide rows (status, date, hidden values…).
  /// Optional so older callers keep working.
  final bool otherFiltersActive;

  const DashboardEmptyState({
    super.key,
    required this.selectedCategory,
    required this.selectedSubtype,
    required this.selectedGmwfSub,
    required this.isSearchActive,
    required this.paymentMethodFilter,
    required this.minAmount,
    required this.maxAmount,
    required this.onClearFilters,
    required this.onAddTap,
    this.otherFiltersActive = false,
  });

  bool get _filtered =>
      selectedCategory != DonationCategory.all ||
      selectedSubtype != null ||
      selectedGmwfSub != null ||
      isSearchActive ||
      paymentMethodFilter != 'All' ||
      minAmount != null ||
      maxAmount != null ||
      otherFiltersActive;

  @override
  Widget build(BuildContext context) {
    final filtered = _filtered;
    // The app-wide empty state (lib/widgets/gmwf_empty_state.dart).
    return Center(
      child: SingleChildScrollView(
        child: GmwfEmptyState(
          illustration: filtered ? GEmptyIllustrationKind.search : GEmptyIllustrationKind.finance,
          title: filtered ? 'No Transactions Found' : 'No donations yet',
          message: filtered
              ? 'We couldn\'t find any donations matching your current filters.'
              : 'Record the first donation and it will be listed here.',
          action: filtered
              ? FilledButton.icon(
                  onPressed: onClearFilters,
                  icon: const Icon(Icons.filter_alt_off_rounded, size: 18),
                  label: const Text('Clear All Filters'),
                )
              : FilledButton.icon(
                  onPressed: onAddTap,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Record First Donation'),
                ),
        ),
      ),
    );
  }
}
