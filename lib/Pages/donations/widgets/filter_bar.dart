// lib/pages/donations/widgets/filter_bar.dart
//
// Category dropdown. Restyled 2026-12-02 to the Office ERP look: theme colours
// only (context.comfort), compact 38 px field like OfficeErpFilter.

import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show Gsp;
import '../donations_shared.dart';

class FilterBar extends StatelessWidget {
  final List<String> categories;
  final String selectedCategory;
  final ValueChanged<String> onCategoryChanged;

  const FilterBar({
    super.key,
    required this.categories,
    required this.selectedCategory,
    required this.onCategoryChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Gsp.sp4),
      child: SizedBox(
        width: 220,
        height: 38,
        child: GmwfSelect<String>(
          label: 'Category',
          value: selectedCategory,
          expand: true,
          height: 38,
          onChanged: onCategoryChanged,
          items: categories.map((catName) {
            final catEnum = DonationCategory.values.firstWhere(
              (e) => e.name == catName,
              orElse: () => DonationCategory.gmwf,
            );
            return GmwfSelectItem<String>(catName, catEnum.label, icon: catEnum.icon);
          }).toList(),
        ),
      ),
    );
  }
}
