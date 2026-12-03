// lib/pages/donations/widgets/dashboard_action_tile.dart
//
// A compact action button. Restyled 2026-12-02 to the Office ERP look: flat
// outlined button, theme colours only (context.comfort), no hover scale or
// glow. Constructor unchanged; [color] tints the icon and the active state.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

class DashboardActionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  final bool isActive;

  const DashboardActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.isActive = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Material(
      color: isActive ? c.brandSoft : c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: isActive ? c.brand : c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        hoverColor: c.textPrimary.withValues(alpha: 0.05),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gsp.sp2 + 2, horizontal: Gsp.sp3),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: isActive ? c.brand : color),
              const SizedBox(width: Gsp.sp2),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: GText.label(isActive ? c.brand : c.textPrimary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
