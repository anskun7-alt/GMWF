// lib/widgets/camp_selection_dialog.dart

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';

class CampSelectionDialog extends StatelessWidget {
  final List<String> assignedCamps;
  final String? currentCamp;
  final ValueChanged<String> onSelected;
  final bool isDismissible;

  const CampSelectionDialog({
    super.key,
    required this.assignedCamps,
    this.currentCamp,
    required this.onSelected,
    this.isDismissible = false,
  });

  static const Map<String, String> _knownLabels = {
    'saddar': 'Saddar Dispensary',
    'kapayya': 'Saddar Dispensary',
    'kapaya': 'Saddar Dispensary',
    'haji_camp': 'Haji Camp Dispensary',
  };

  static String getLabel(String id) {
    final key = id.trim().toLowerCase();
    if (_knownLabels.containsKey(key)) return _knownLabels[key]!;
    return id.split('_').map((word) => word.isEmpty ? '' : '${word[0].toUpperCase()}${word.substring(1)}').join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.comfort;

    final content = Container(
      padding: const EdgeInsets.fromLTRB(24, 20, 16, 20),
      constraints: const BoxConstraints(maxWidth: 480),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c.brand.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.local_hospital_rounded, color: c.brand, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Select Active Facility',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.textPrimary),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Which camp facility are you working at right now?',
                      style: TextStyle(fontSize: 13, color: c.textSecondary),
                    ),
                  ],
                ),
              ),
              if (isDismissible)
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  tooltip: 'Close',
                  icon: Icon(Icons.close_rounded, size: 20, color: c.textMuted),
                ),
            ],
          ),
          const SizedBox(height: 20),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                children: assignedCamps.map((campId) {
                  final isSelected = campId.toLowerCase().trim() == currentCamp?.toLowerCase().trim();
                  final label = getLabel(campId);

                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: isSelected
                          ? c.brand.withValues(alpha: 0.12)
                          : c.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(
                          color: isSelected ? c.brand : c.border,
                          width: isSelected ? 1.6 : 1,
                        ),
                      ),
                      child: InkWell(
                        onTap: () {
                          onSelected(campId);
                          if (isDismissible && Navigator.canPop(context)) {
                            Navigator.of(context).pop();
                          }
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          child: Row(
                            children: [
                              Icon(
                                Icons.location_on_rounded,
                                color: isSelected ? c.brand : c.textMuted,
                                size: 20,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  label,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                                    color: isSelected ? c.brand : c.textPrimary,
                                  ),
                                ),
                              ),
                              if (isSelected)
                                Icon(Icons.check_circle_rounded, color: c.brand, size: 20),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
        ],
      ),
    );

    if (isDismissible) {
      return Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: content,
      );
    }

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Card(
            elevation: 4,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
            child: content,
          ),
        ),
      ),
    );
  }

  static Future<void> showSwitchCampDialog(BuildContext context, {
    required List<String> assignedCamps,
    required String? currentCamp,
    required ValueChanged<String> onSelected,
  }) {
    return showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => CampSelectionDialog(
        assignedCamps: assignedCamps,
        currentCamp: currentCamp,
        onSelected: onSelected,
        isDismissible: true,
      ),
    );
  }
}
