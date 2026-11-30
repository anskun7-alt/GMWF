// lib/services/role_simulator_service.dart

import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';

class RoleSimulatorService {
  static final ValueNotifier<String?> activeSimulationRole = ValueNotifier<String?>(null);

  static void simulate(String? role) {
    activeSimulationRole.value = role?.toLowerCase().trim();
  }

  static void reset() {
    activeSimulationRole.value = null;
  }

  static bool get isSimulating => activeSimulationRole.value != null && activeSimulationRole.value!.isNotEmpty;

  static bool canAccessSimulator(String? userRole) {
    if (userRole == null || userRole.isEmpty) return false;
    final r = userRole.toLowerCase().trim();
    // Strictly restricted to Chairman and the built-in account (Ans / Global Admin)
    const allowedRoles = [
      'chairman',
      'global admin',
      'global user',
      'global',
      'ans',
    ];
    return allowedRoles.any((allowed) => r.contains(allowed));
  }


  static void showRoleSelectorModal(BuildContext context) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final c = ctx.comfort;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
          child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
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
                    child: Icon(Icons.preview_rounded, color: c.brand, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Live Role Simulator',
                      style: TextStyle(color: c.textPrimary, fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: c.textMuted),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Select any role below to preview how that user experiences the GMWF system in real-time, without logging out.',
                style: TextStyle(color: c.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: 16),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    _buildRoleOption(ctx, 'chairman', 'Chairman (God Mode Dashboard)', 'Full unrestricted foundation access', c.warning),
                    _buildRoleOption(ctx, 'ceo', 'CEO / HQ Executive', 'Global modular executive hub', c.info),
                    _buildRoleOption(ctx, 'branch manager', 'Branch Manager', 'Branch modular dashboard & operational overview', c.info),
                    _buildRoleOption(ctx, 'supervisor', 'Supervisor', 'Supervisory overview of branch activities', c.textMuted),
                    _buildRoleOption(ctx, 'doctor', 'Doctor', 'Consultation room, patient queue & prescriptions', c.brand),
                    _buildRoleOption(ctx, 'receptionist', 'Receptionist', 'Patient registration, search & token issuing', c.info),
                    _buildRoleOption(ctx, 'dispenser', 'Dispensary / Pharmacist', 'Medicine stock, dispensing & serial status', c.success),
                    _buildRoleOption(ctx, 'donations', 'Donations Officer', 'Receipt issuing, donors & Zakat book', c.warning),
                    _buildRoleOption(ctx, 'finance', 'Finance & Payroll Officer', 'Double-entry ledger, salaries & loan repayments', c.brand),
                    _buildRoleOption(ctx, 'office boy', 'Office Boy (Food Tokens)', 'Food distribution tokens & ration vouchers', c.danger),
                    _buildRoleOption(ctx, 'kitchen', 'Dasterkhwaan (Kitchen)', 'Meal cooking queues & daily headcount', c.warning),
                    _buildRoleOption(ctx, 'madrassa admin', 'Madrassa Principal / Admin', 'Madrassa Management Hub, student records, daily logs & attendance', c.brand),
                    _buildRoleOption(ctx, 'madrassa teacher', 'Madrassa Teacher', 'Teacher attendance, student grading & Quranic classes', c.brand),
                    _buildRoleOption(ctx, 'madrassa parent', 'Madrassa Guardian / Parent', 'Parent portal for student progress & attendance', c.info),
                    _buildRoleOption(ctx, 'school admin', 'School Admin / Principal', 'GMWF Model School principal dashboard', c.danger),
                    _buildRoleOption(ctx, 'school teacher', 'School Teacher', 'Classroom management & student attendance', c.danger),
                  ],
                ),
              ),
            ],
          ),
          ),
        );
      },
    );
  }

  static Widget _buildRoleOption(
    BuildContext context,
    String roleKey,
    String title,
    String subtitle,
    Color accent,
  ) {
    final c = context.comfort;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        onTap: () {
          Navigator.pop(context);
          simulate(roleKey);
        },
        leading: Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(Icons.verified_user_rounded, color: accent, size: 18),
        ),
        title: Text(title, style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600, fontSize: 13)),
        subtitle: Text(subtitle, style: TextStyle(color: c.textSecondary, fontSize: 11)),
        trailing: Icon(Icons.arrow_forward_ios_rounded, color: c.textMuted, size: 14),
      ),
    );
  }
}
