// lib/pages/donations/widgets/filter_bar.dart
//
// Category dropdown. Restyled 2026-12-02 to the Office ERP look: theme colours
// only (context.comfort), compact 38 px field like OfficeErpFilter.

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GText, Gsp;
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
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.only(bottom: Gsp.sp4),
      child: SizedBox(
        width: 220,
        height: 38,
        child: DropdownButtonFormField<String>(
          key: ValueKey('category-$selectedCategory'),
          initialValue: selectedCategory,
          isExpanded: true,
          isDense: true,
          style: GText.body2(c.textPrimary),
          decoration: const InputDecoration(
            isDense: true,
            labelText: 'Category',
            contentPadding: EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
          ),
          onChanged: (val) {
            if (val != null) onCategoryChanged(val);
          },
          items: categories.map((catName) {
            final catEnum = DonationCategory.values.firstWhere(
              (e) => e.name == catName,
              orElse: () => DonationCategory.gmwf,
            );
            return DropdownMenuItem<String>(
              value: catName,
              child: Row(
                children: [
                  Icon(catEnum.icon, size: 16, color: catEnum.toneOf(context)),
                  const SizedBox(width: Gsp.sp2),
                  Flexible(child: Text(catEnum.label, overflow: TextOverflow.ellipsis)),
                ],
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}
