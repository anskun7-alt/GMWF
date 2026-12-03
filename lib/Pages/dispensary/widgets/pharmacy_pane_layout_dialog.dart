// lib/pages/dispensary/widgets/pharmacy_pane_layout_dialog.dart
//
// Modal dialog allowing the user to view all available 3-column pharmacy layouts
// and directly select their preferred order (Tokens, Register/Vitals, Dispense).

import 'package:flutter/material.dart';
import '../../../../design/design_system.dart';
import '../../../../services/dispensary_preferences_service.dart';

class PharmacyPaneLayoutDialog extends StatefulWidget {
  final String? userId;
  final ValueChanged<String>? onSelected;

  const PharmacyPaneLayoutDialog({
    super.key,
    this.userId,
    this.onSelected,
  });

  /// Opens the selection dialog and returns the selected layout id if changed.
  static Future<String?> show(
    BuildContext context, {
    String? userId,
    ValueChanged<String>? onSelected,
  }) {
    return showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => PharmacyPaneLayoutDialog(
        userId: userId,
        onSelected: onSelected,
      ),
    );
  }

  @override
  State<PharmacyPaneLayoutDialog> createState() => _PharmacyPaneLayoutDialogState();
}

class _PharmacyPaneLayoutDialogState extends State<PharmacyPaneLayoutDialog> {
  late String _selectedOrder;

  @override
  void initState() {
    super.initState();
    _selectedOrder = DispensaryPreferencesService.getPharmacyPaneOrder(widget.userId);
  }

  Future<void> _selectLayout(String layoutId, String title) async {
    setState(() => _selectedOrder = layoutId);
    await DispensaryPreferencesService.setPharmacyPaneOrder(layoutId, explicitUserKey: widget.userId);
    AppToast.show(
      message: 'Columns updated: $title',
      kind: GToastKind.success,
    );
    widget.onSelected?.call(layoutId);
    if (mounted) {
      Navigator.of(context).pop(layoutId);
    }
  }

  List<_PaneInfo> _resolvePanes(String id) {
    const tokens = _PaneInfo('Tokens List', Icons.receipt_long_rounded, _PaneTone.tokens);
    const dispense = _PaneInfo('Dispense Form', Icons.medication_outlined, _PaneTone.dispense);
    const register = _PaneInfo('Register / Vitals', Icons.person_outline_rounded, _PaneTone.register);
    switch (id) {
      case DispensaryPreferencesService.paneLayoutTokensDispenseReception:
        return const [tokens, dispense, register];
      case DispensaryPreferencesService.paneLayoutReceptionTokensDispense:
        return const [register, tokens, dispense];
      case DispensaryPreferencesService.paneLayoutReceptionDispenseTokens:
        return const [register, dispense, tokens];
      case DispensaryPreferencesService.paneLayoutDispenseTokensReception:
        return const [dispense, tokens, register];
      case DispensaryPreferencesService.paneLayoutDispenseReceptionTokens:
        return const [dispense, register, tokens];
      case DispensaryPreferencesService.paneLayoutTokensReceptionDispense:
      default:
        return const [tokens, register, dispense];
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final layouts = DispensaryPreferencesService.availablePaneLayouts;

    // Dialog shell as in office/offboard_dialog.dart: header with a bottom
    // rule, scrolling body, footer with a top rule.
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 720),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.brand.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.view_column_rounded, size: 18, color: c.brand),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Pharmacy Column Layout',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Select your preferred panel arrangement for the single-screen desk',
                          style: TextStyle(fontSize: 12, color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, color: c.textSecondary),
                    tooltip: 'Close',
                  ),
                ],
              ),
            ),

            // Available options list
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
                child: Column(
                  children: layouts.map((layout) {
                    final id = layout['id']!;
                    final title = layout['title']!;
                    final subtitle = layout['subtitle']!;
                    final isSelected = _selectedOrder == id;
                    final isDefault = id == DispensaryPreferencesService.paneLayoutTokensReceptionDispense;
                    final panes = _resolvePanes(id);

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: InkWell(
                        onTap: () => _selectLayout(id, title),
                        borderRadius: BorderRadius.circular(14),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          decoration: BoxDecoration(
                            color: isSelected ? c.brandSoft : c.surfaceSunken,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isSelected ? c.brand : c.border,
                              width: isSelected ? 1.8 : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    isSelected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                                    size: 20,
                                    color: isSelected ? c.brand : c.textMuted,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Row(
                                      children: [
                                        Text(
                                          title,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                                            color: c.textPrimary,
                                          ),
                                        ),
                                        if (isDefault) ...[
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                            decoration: BoxDecoration(
                                              color: c.textMuted.withValues(alpha: 0.12),
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              'Default',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.w600,
                                                color: c.textSecondary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Padding(
                                padding: const EdgeInsetsDirectional.only(start: 30),
                                child: Text(
                                  subtitle,
                                  style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                                ),
                              ),
                              const SizedBox(height: 8),
                              // Visual preview sequence badges
                              Padding(
                                padding: const EdgeInsetsDirectional.only(start: 30),
                                child: Row(
                                  children: [
                                    for (var i = 0; i < panes.length; i++) ...[
                                      _buildPaneBadge(panes[i], c),
                                      if (i < panes.length - 1)
                                        Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 4),
                                          child: Icon(
                                            Icons.arrow_forward_rounded,
                                            size: 11,
                                            color: c.textMuted,
                                          ),
                                        ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),

            // Footer
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.border)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton.icon(
                    onPressed: () => _selectLayout(
                      DispensaryPreferencesService.paneLayoutTokensReceptionDispense,
                      'List · Token · Dispense (Default)',
                    ),
                    icon: const Icon(Icons.restore_rounded, size: 16),
                    label: const Text('Reset to Default'),
                    style: TextButton.styleFrom(foregroundColor: c.textSecondary),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(_selectedOrder),
                    style: FilledButton.styleFrom(
                      backgroundColor: c.brand,
                      foregroundColor: c.onBrand,
                    ),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPaneBadge(_PaneInfo pane, GComfortColors c) {
    final color = switch (pane.tone) {
      _PaneTone.tokens => c.success,
      _PaneTone.dispense => c.brand,
      _PaneTone.register => c.info,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.30), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(pane.icon, size: 11, color: color),
          const SizedBox(width: 4),
          Text(
            pane.name,
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }
}

enum _PaneTone { tokens, dispense, register }

class _PaneInfo {
  final String name;
  final IconData icon;
  final _PaneTone tone;

  const _PaneInfo(this.name, this.icon, this.tone);
}
