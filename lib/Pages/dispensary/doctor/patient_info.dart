// lib/pages/dispensary/doctor/patient_info.dart (updated)

import 'package:gmwf/utils/quiet_log.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hive/hive.dart';
import 'package:gmwf/design/components/flushbar_compat.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/token_patient_rules.dart';
import '../../../services/staff_patient_link_service.dart';
import '../../../services/vitals_temp_unit.dart';
import '../../../realtime/realtime_manager.dart';
import '../../../realtime/realtime_events.dart';
import 'package:gmwf/design/design_system.dart';
import 'doctor_right_panel.dart' show DoctorDeskDialog;

enum VitalStatus {
  normal,      // Safe: Green
  warning,     // A little high / mild: Amber / Yellow
  critical,    // High or severe low: Red
  neutral,     // N/A or default: Slate / Muted
}

class VitalEvaluation {
  final String displayValue;
  final VitalStatus status;
  final Color color;

  /// True when the reading is out of range on the LOW side (e.g. BP 90/50).
  /// Screens must show "LOW" for these, never "HIGH".
  final bool isLow;

  const VitalEvaluation({
    required this.displayValue,
    required this.status,
    required this.color,
    this.isLow = false,
  });

  /// Short tag for the vital card: HIGH / LOW / WATCH, or null when normal.
  String? get statusTag {
    switch (status) {
      case VitalStatus.critical:
        return isLow ? 'LOW' : 'HIGH';
      case VitalStatus.warning:
        return isLow ? 'LOW' : 'WATCH';
      default:
        return null;
    }
  }
}

class PatientInfo extends StatelessWidget {
  final Map<String, dynamic>? patientData;
  final String? doctorId;
  final String? doctorName;
  final String? branchId;
  final ValueChanged<Map<String, dynamic>>? onVitalsUpdated;
  final VoidCallback? onSkipPatient;

  const PatientInfo({
    super.key,
    required this.patientData,
    this.doctorId,
    this.doctorName,
    this.branchId,
    this.onVitalsUpdated,
    this.onSkipPatient,
  });

  /// Colours of the vital statuses (critical = danger, warning, normal = success).
  /// This screen passes `colors: context.comfort` so the user's theme is followed;
  /// other callers (no colours given) get the standard light / dark set.
  static GComfortColors _vitalColors(bool isDark, GComfortColors? colors) =>
      colors ?? (isDark ? GComfortColors.dark : GComfortColors.light);

  /// Extract a clean token number (e.g. '#005' or '#002') strictly within 001..999
  static String formatDisplayToken(String? serial) {
    if (serial == null || serial.trim().isEmpty) return '-';
    final token = LocalStorageService.formatTokenDisplay(serial);
    return token.isNotEmpty ? '#$token' : '-';
  }

  static VitalEvaluation evaluateBp(dynamic rawBp, bool isDark, {GComfortColors? colors}) {
    final c = _vitalColors(isDark, colors);
    if (rawBp == null) {
      return VitalEvaluation(
        displayValue: 'N/A',
        status: VitalStatus.neutral,
        color: c.textSecondary,
      );
    }
    final s = rawBp.toString().trim();
    if (s.isEmpty || s == '-' || s.toUpperCase() == 'N/A') {
      return VitalEvaluation(
        displayValue: 'N/A',
        status: VitalStatus.neutral,
        color: c.textSecondary,
      );
    }

    int? sys;
    int? dia;
    if (s.contains('/')) {
      final parts = s.split('/');
      sys = int.tryParse(parts[0].trim());
      if (parts.length > 1) {
        dia = int.tryParse(parts[1].trim());
      }
    } else {
      sys = int.tryParse(s);
    }

    if (sys == null && dia == null) {
      return VitalEvaluation(
        displayValue: s,
        status: VitalStatus.neutral,
        color: c.textPrimary,
      );
    }

    // Critical High: Sys >= 140 or Dia >= 90
    // Critical Low: Sys < 90 or Dia < 60
    // Warning (A little high): Sys 121..139 or Dia 81..89
    // Safe / Normal: Sys 90..120 and Dia 60..80
    final bool isCritHigh = (sys != null && sys >= 140) || (dia != null && dia >= 90);
    final bool isCritLow  = (sys != null && sys < 90)  || (dia != null && dia < 60);
    final bool isWarnHigh = (sys != null && sys >= 121 && sys < 140) || (dia != null && dia >= 81 && dia < 90);

    if (isCritHigh || isCritLow) {
      return VitalEvaluation(
        displayValue: s,
        status: VitalStatus.critical,
        color: c.danger, // Vivid Red
        // A high reading wins if one number is high and the other low.
        isLow: isCritLow && !isCritHigh,
      );
    } else if (isWarnHigh) {
      return VitalEvaluation(
        displayValue: s,
        status: VitalStatus.warning,
        color: c.warning, // Amber / Yellow
      );
    } else {
      return VitalEvaluation(
        displayValue: s,
        status: VitalStatus.normal,
        color: c.success, // Green
      );
    }
  }

  static VitalEvaluation evaluateTemp(dynamic rawTemp, bool isDark, {GComfortColors? colors}) {
    final c = _vitalColors(isDark, colors);
    if (rawTemp == null) {
      return VitalEvaluation(
        displayValue: 'N/A',
        status: VitalStatus.neutral,
        color: c.textSecondary,
      );
    }
    final s = rawTemp.toString().trim();
    if (s.isEmpty || s == '-' || s.toUpperCase() == 'N/A') {
      return VitalEvaluation(
        displayValue: 'N/A',
        status: VitalStatus.neutral,
        color: c.textSecondary,
      );
    }

    final cleanStr = s.replaceAll('°C', '').replaceAll('°F', '').replaceAll('C', '').replaceAll('F', '').trim();
    final val = double.tryParse(cleanStr);
    if (val == null) {
      return VitalEvaluation(
        displayValue: s,
        status: VitalStatus.neutral,
        color: c.textPrimary,
      );
    }

    // Shown in the unit it was entered in (the receptionist picks °C / °F,
    // user 2026-12-09). A body temperature above 50 can only be °F.
    final isCelsius = val <= 50.0;
    final displayVal = '$val${isCelsius ? '°C' : '°F'}';

    bool isCritical = false;
    bool isWarning = false;

    if (isCelsius) {
      if (val > 38.0 || val < 35.0) {
        isCritical = true;
      } else if (val >= 37.3 && val <= 38.0) {
        isWarning = true;
      }
    } else {
      if (val > 100.4 || val < 95.0) {
        isCritical = true;
      } else if (val >= 99.1 && val <= 100.4) {
        isWarning = true;
      }
    }

    if (isCritical) {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.critical,
        color: c.danger, // Vivid Red
        isLow: isCelsius ? val < 35.0 : val < 95.0,
      );
    } else if (isWarning) {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.warning,
        color: c.warning, // Amber / Yellow
      );
    } else {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.normal,
        color: c.success, // Green
      );
    }
  }

  static VitalEvaluation evaluateSugar(dynamic rawSugar, bool isDark, {GComfortColors? colors}) {
    final c = _vitalColors(isDark, colors);
    if (rawSugar == null) {
      return VitalEvaluation(
        displayValue: 'N/A',
        status: VitalStatus.neutral,
        color: c.textSecondary,
      );
    }
    final s = rawSugar.toString().trim();
    if (s.isEmpty || s == '-' || s.toUpperCase() == 'N/A') {
      return VitalEvaluation(
        displayValue: 'N/A',
        status: VitalStatus.neutral,
        color: c.textSecondary,
      );
    }

    final cleanStr = s.replaceAll(RegExp(r'[^\d.]'), '').trim();
    final val = double.tryParse(cleanStr);
    if (val == null) {
      return VitalEvaluation(
        displayValue: s,
        status: VitalStatus.neutral,
        color: c.textPrimary,
      );
    }

    final displayVal = s.toLowerCase().contains('mg') ? s : '$s mg/dL';

    if (val >= 200 || val < 70) {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.critical,
        color: c.danger, // Vivid Red
        isLow: val < 70,
      );
    } else if (val >= 141 && val < 200) {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.warning,
        color: c.warning, // Amber / Yellow
      );
    } else {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.normal,
        color: c.success, // Green
      );
    }
  }

  static VitalEvaluation evaluateWeight(dynamic rawWeight, bool isDark, {GComfortColors? colors}) {
    final c = _vitalColors(isDark, colors);
    if (rawWeight == null) {
      return VitalEvaluation(
        displayValue: 'N/A kg',
        status: VitalStatus.neutral,
        color: c.textSecondary,
      );
    }
    final s = rawWeight.toString().trim();
    if (s.isEmpty || s == '-' || s.toUpperCase() == 'N/A') {
      return VitalEvaluation(
        displayValue: 'N/A kg',
        status: VitalStatus.neutral,
        color: c.textSecondary,
      );
    }

    final cleanStr = s.replaceAll(RegExp(r'[^\d.]'), '').trim();
    final val = double.tryParse(cleanStr);
    if (val == null) {
      return VitalEvaluation(
        displayValue: s,
        status: VitalStatus.neutral,
        color: c.textPrimary,
      );
    }

    final displayVal = s.toLowerCase().contains('kg') ? s : '$s kg';

    // Weight clinical evaluation:
    // >= 100 kg: Dangerous Obesity -> RED
    // >= 85 kg: Overweight warning -> AMBER / YELLOW
    // < 35 kg: Dangerously low weight -> RED
    // < 45 kg: Underweight warning -> AMBER / YELLOW
    // 45 - 84 kg: Normal healthy range -> GREEN
    if (val >= 100) {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.critical,
        color: c.danger, // Red (Dangerous)
      );
    } else if (val >= 85) {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.warning,
        color: c.warning, // Amber / Yellow (High)
      );
    } else if (val < 35) {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.critical,
        color: c.danger, // Red (Severe low)
        isLow: true,
      );
    } else if (val < 45) {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.warning,
        color: c.warning, // Amber / Yellow (Low)
        isLow: true,
      );
    } else {
      return VitalEvaluation(
        displayValue: displayVal,
        status: VitalStatus.normal,
        color: c.success, // Green (Normal)
      );
    }
  }

  static VitalEvaluation evaluateBloodGroup(dynamic rawBg, bool isDark, {GComfortColors? colors}) {
    final c = _vitalColors(isDark, colors);
    final s = (rawBg ?? '').toString().trim();
    final isMissing = s.isEmpty || s == '-' || s.toUpperCase() == 'N/A';
    return VitalEvaluation(
      displayValue: isMissing ? 'N/A' : s,
      status: VitalStatus.neutral,
      color: c.textPrimary,
    );
  }

  Widget _buildVitalCell({
    required Map<String, dynamic> vital,
    required GComfortColors c,
    required bool compact,
  }) {
    final label = vital['label'] as String;
    final eval  = vital['eval'] as VitalEvaluation;
    final icon  = vital['icon'] as IconData;
    final sub   = vital['sub'] as String?;
    final unit  = (vital['unit'] ?? '').toString();

    final isWarn = eval.status == VitalStatus.warning;
    final isCrit = eval.status == VitalStatus.critical;

    final Color bgColor;
    final Color borderColor;
    final Color valueColor;
    final String? statusTag;
    final Color tagColor;

    if (isCrit) {
      bgColor = c.dangerBg;
      borderColor = c.danger.withValues(alpha: 0.45);
      valueColor = c.danger;
      statusTag = eval.statusTag;
      tagColor = c.danger;
    } else if (isWarn) {
      bgColor = c.warningBg;
      borderColor = c.warning.withValues(alpha: 0.45);
      valueColor = c.warning;
      statusTag = eval.statusTag;
      tagColor = c.warning;
    } else if (eval.status == VitalStatus.normal) {
      final Color accent = label == 'Sugar'
          ? c.info
          : (label == 'Blood'
              ? c.danger
              : (label == 'Weight' ? c.success : c.brand));
      bgColor = Color.alphaBlend(accent.withValues(alpha: 0.08), c.surface);
      borderColor = accent.withValues(alpha: 0.3);
      valueColor = c.textPrimary;
      statusTag = null;
      tagColor = accent;
    } else {
      bgColor = c.surfaceSunken;
      borderColor = c.border;
      valueColor = c.textMuted;
      statusTag = null;
      tagColor = Colors.transparent;
    }

    final iconColor = isCrit || isWarn
        ? tagColor
        : (eval.status == VitalStatus.normal
            ? tagColor
            : (c.textSecondary));

    // Strip unit from displayValue if we render unit separately for clean hierarchy
    String mainVal = eval.displayValue;
    if (unit.isNotEmpty && mainVal.endsWith(unit)) {
      mainVal = mainVal.substring(0, mainVal.length - unit.length).trim();
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 7 : 8,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: eval.status == VitalStatus.neutral
              ? borderColor.withValues(alpha: 0.55)
              : borderColor,
          width: (isCrit || isWarn) ? 1.2 : 1.0,
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: compact ? 11 : 12, color: iconColor),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    fontSize: compact ? 9.5 : 10,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                    color: isCrit || isWarn
                        ? tagColor
                        : (c.textSecondary),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (statusTag != null)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: tagColor.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    statusTag,
                    style: TextStyle(
                      fontSize: 8.5,
                      fontWeight: FontWeight.w800,
                      color: tagColor,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 5),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  eval.status == VitalStatus.neutral ? '—' : mainVal,
                  style: TextStyle(
                    fontSize: compact ? 14 : 16,
                    fontWeight: FontWeight.w800,
                    color: valueColor,
                    letterSpacing: -0.2,
                  ),
                  maxLines: 1,
                ),
                if (eval.status != VitalStatus.neutral &&
                    (unit.isNotEmpty || label == 'BP')) ...[
                  const SizedBox(width: 4),
                  Text(
                    unit.isNotEmpty ? unit : 'mmHg',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w500,
                      color: isCrit || isWarn
                          ? tagColor.withValues(alpha: 0.85)
                          : c.textMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (sub != null && sub.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              sub,
              style: TextStyle(
                fontSize: 8.5,
                fontWeight: FontWeight.w600,
                color: c.textSecondary,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  void _showEditVitalsDialog(BuildContext context, Map<String, dynamic> patient) {
    final vitals = Map<String, dynamic>.from(patient['vitals'] ?? {});
    final recVitals = (vitals['receptionistVitals'] is Map)
        ? Map<String, dynamic>.from(vitals['receptionistVitals'])
        : <String, dynamic>{};
    final docVitals = (vitals['doctorVitals'] is Map)
        ? Map<String, dynamic>.from(vitals['doctorVitals'])
        : <String, dynamic>{};

    final currentBp = (vitals['bp'] ?? '').toString();
    String initSys = '';
    String initDia = '';
    if (currentBp.contains('/')) {
      final parts = currentBp.split('/');
      initSys = parts[0].trim();
      if (parts.length > 1) initDia = parts[1].trim();
    } else if (currentBp != 'N/A') {
      initSys = currentBp;
    }

    final sysCtrl  = TextEditingController(text: initSys);
    final diaCtrl  = TextEditingController(text: initDia);
    final tempCtrl = TextEditingController(text: (vitals['temp'] ?? '').toString() == 'N/A' ? '' : (vitals['temp'] ?? '').toString());
    final sugarCtrl = TextEditingController(text: (vitals['sugar'] ?? '').toString());
    final weightCtrl = TextEditingController(text: (vitals['weight'] ?? '').toString() == 'N/A' ? '' : (vitals['weight'] ?? '').toString());

    final recBp = recVitals['bp'] ?? vitals['bp'] ?? 'N/A';
    final recTemp = recVitals['temp'] ?? vitals['temp'] ?? 'N/A';
    // The doctor edits in the unit the receptionist used for this token.
    final tokenTempUnit = VitalsTempUnit.unitFor(vitals['temp'], storedUnit: vitals['tempUnit']);
    final recBy = recVitals['addedBy'] ?? patient['createdByName'] ?? 'Receptionist';

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final c = ctx.comfort;
        return DoctorDeskDialog(
          icon: Icons.edit_note_rounded,
          title: 'Edit Vitals & View Audit',
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ── Audit info header: What receptionist added ─────────────
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: c.infoBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.info.withValues(alpha: 0.35)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.support_agent_rounded, size: 18, color: c.info),
                            const SizedBox(width: 6),
                            Text(
                              'Added by Receptionist ($recBy)',
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.info),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'BP: $recBp | Temp: ${VitalsTempUnit.label(recTemp, storedUnit: recVitals['tempUnit'] ?? vitals['tempUnit'])} | Weight: ${recVitals['weight'] ?? 'N/A'} kg',
                          style: TextStyle(fontSize: 12, color: c.textPrimary),
                        ),
                      ],
                    ),
                  ),
                  if (docVitals.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: c.warningBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.medical_services_rounded, size: 18, color: c.warning),
                              const SizedBox(width: 6),
                              Text(
                                'Previous Doctor Update (${docVitals['updatedBy'] ?? 'Doctor'})',
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: c.warning),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'BP: ${docVitals['bp'] ?? 'N/A'} | Temp: ${VitalsTempUnit.label(docVitals['temp'] ?? 'N/A', storedUnit: docVitals['tempUnit'])}',
                            style: TextStyle(fontSize: 12, color: c.textPrimary),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    'Update Vitals (Doctor):',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: c.brand),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: sysCtrl,
                          maxLength: 3,
                          keyboardType: TextInputType.number,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                          decoration: InputDecoration(
                            labelText: 'Systolic BP',
                            hintText: 'e.g. 120',
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            counterText: '',
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text('/', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: c.textSecondary)),
                      ),
                    Expanded(
                      child: TextField(
                        controller: diaCtrl,
                        maxLength: 3,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        decoration: InputDecoration(
                          labelText: 'Diastolic BP',
                          hintText: 'e.g. 80',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          counterText: '',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: tempCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                    LengthLimitingTextInputFormatter(5),
                  ],
                  decoration: InputDecoration(
                    labelText: 'Temperature (${VitalsTempUnit.symbol(tokenTempUnit)})',
                    hintText: tokenTempUnit == VitalsTempUnit.fahrenheit ? 'e.g. 98.6' : 'e.g. 37.0',
                    prefixIcon: const Icon(Icons.thermostat),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: sugarCtrl,
                        maxLength: 3,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        decoration: InputDecoration(
                          labelText: 'Sugar (optional)',
                          prefixIcon: const Icon(Icons.opacity),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          counterText: '',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: weightCtrl,
                        maxLength: 3,
                        keyboardType: TextInputType.number,
                        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        decoration: InputDecoration(
                          labelText: 'Weight (kg)',
                          prefixIcon: const Icon(Icons.monitor_weight),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          counterText: '',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel', style: TextStyle(color: c.textSecondary)),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: c.brand,
              foregroundColor: c.onBrand,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            icon: const Icon(Icons.save_rounded, size: 18),
            label: const Text('Save Updated Vitals'),
            onPressed: () async {
              final sys = sysCtrl.text.trim();
              final dia = diaCtrl.text.trim();
              final bpVal = (sys.isNotEmpty && dia.isNotEmpty) ? '$sys/$dia' : (sys.isNotEmpty ? sys : 'N/A');
              final tempVal = tempCtrl.text.trim().isNotEmpty ? tempCtrl.text.trim() : 'N/A';
              final tempUnitVal = VitalsTempUnit.unitFor(tempVal, storedUnit: tokenTempUnit);
              final sugarVal = sugarCtrl.text.trim();
              final weightVal = weightCtrl.text.trim().isNotEmpty ? weightCtrl.text.trim() : 'N/A';
              final nowIso = DateTime.now().toIso8601String();
              final docName = doctorName ?? 'Doctor';
              final docId   = doctorId ?? '';

              final auditList = List<Map<String, dynamic>>.from(
                (vitals['auditTrail'] as List<dynamic>?)?.map((e) => Map<String, dynamic>.from(e as Map)) ?? []
              );

              auditList.add({
                'role': 'doctor',
                'action': 'Updated vitals',
                'by': docName,
                'byId': docId,
                'at': nowIso,
                'bp': bpVal,
                'temp': tempVal,
                'tempUnit': tempUnitVal,
                'weight': weightVal,
                if (sugarVal.isNotEmpty) 'sugar': sugarVal,
              });

              vitals['bp'] = bpVal;
              vitals['temp'] = tempVal;
              vitals['tempUnit'] = tempUnitVal;
              vitals['weight'] = weightVal;
              if (sugarVal.isNotEmpty) vitals['sugar'] = sugarVal;
              vitals['doctorVitals'] = {
                'bp': bpVal,
                'temp': tempVal,
                'tempUnit': tempUnitVal,
                'weight': weightVal,
                if (sugarVal.isNotEmpty) 'sugar': sugarVal,
                'updatedBy': docName,
                'updatedById': docId,
                'updatedAt': nowIso,
              };
              vitals['auditTrail'] = auditList;
              patient['vitals'] = vitals;

              // Save to Hive
              final serial = patient['serial']?.toString().trim() ?? '';
              final bId    = (branchId ?? patient['branchId']?.toString() ?? '').trim();
              if (serial.isNotEmpty && bId.isNotEmpty) {
                await LocalStorageService.updateLocalEntryField(bId, serial, {'vitals': vitals});
                final updatedEntry = LocalStorageService.getLocalEntry(bId, serial);
                if (updatedEntry != null) {
                  try {
                    RealtimeManager().sendMessage({
                      ...RealtimeEvents.payload(
                        type: RealtimeEvents.saveEntry,
                        branchId: bId,
                        data: updatedEntry,
                      ),
                    });
                  } catch (e, st) { logQuiet(e, st, 'patient_info#1'); }
                }
              }

              if (context.mounted) {
                Navigator.pop(ctx);
                onVitalsUpdated?.call(vitals);
                Flushbar(
                  message: '✅ Vitals updated and audit trail saved',
                  backgroundColor: context.comfort.success,
                  duration: const Duration(seconds: 3),
                ).show(context);
              }
            },
          ),
        ],
      );
    },
  );
}

  String? _resolveGuardianName(Map<String, dynamic> patient) {
    if (patient['guardianName'] != null && patient['guardianName'].toString().trim().isNotEmpty) {
      return patient['guardianName'].toString().trim();
    }
    final gCnic = (patient['guardianCnic'] ?? '').toString().trim();
    if (gCnic.isEmpty) return null;

    try {
      final bId = branchId ?? patient['branchId']?.toString();
      final list = LocalStorageService.searchPatientsByCnicOrGuardian(gCnic, branchId: bId);
      for (final p in list) {
        final isAdult = p['isAdult'] == true ||
            (p['guardianCnic'] == null || (p['guardianCnic'] as String).trim().isEmpty);
        if (isAdult) {
          final gName = (p['patientName'] ?? p['name'] ?? p['fullName'])?.toString().trim();
          if (gName != null && gName.isNotEmpty) return gName;
        }
      }
      if (list.isNotEmpty) {
        final gName = (list.first['patientName'] ?? list.first['name'] ?? list.first['fullName'])?.toString().trim();
        if (gName != null && gName.isNotEmpty) return gName;
      }
    } catch (e, st) { logQuiet(e, st, 'patient_info#2'); }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (patientData == null || patientData!.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.person_search, size: 50, color: context.comfort.textMuted),
            const SizedBox(height: 8),
            Text(
              "Select a patient to view details",
              style: TextStyle(fontSize: 14, color: context.comfort.textSecondary),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    final patient = patientData!;
    final vitals  = Map<String, dynamic>.from(patient['vitals'] ?? {});
    final recVitals = (vitals['receptionistVitals'] is Map) ? Map<String, dynamic>.from(vitals['receptionistVitals']) : {};
    final docVitals = (vitals['doctorVitals'] is Map) ? Map<String, dynamic>.from(vitals['doctorVitals']) : {};
    final hasDocUpdate = docVitals.isNotEmpty;
    final recBp   = recVitals['bp'] ?? (hasDocUpdate ? 'Rec' : null);
    final recTemp = recVitals['temp'] ?? (hasDocUpdate ? 'Rec' : null);
    final recSugar = recVitals['sugar'];
    final recWeight = recVitals['weight'];

    final pId = (patient['patientId'] ?? '').toString().trim();
    // The record found by the token's id only when it is the token's person (on some PCs
    // that id holds another family member, 2026-12-09); else the token's own details.
    final localPatient = pId.isNotEmpty
        ? TokenPatientRules.recordFor(LocalStorageService.getLocalPatient(pId), patient)
        : null;
    final resolvedCanonicalName = LocalStorageService.resolveCanonicalPatientName(localPatient ?? patient);
    final patientName = (resolvedCanonicalName.isNotEmpty
            ? resolvedCanonicalName
            : (patient['patientName'] ?? patient['name'] ?? 'Unknown Patient'))
        .toString();
    final guardianName = _resolveGuardianName(patient);
    final isChild = (patient['guardianCnic'] != null && patient['guardianCnic'].toString().trim().isNotEmpty) ||
        (patient['isAdult'] == false);

    final ageStr = (vitals['age'] ?? patient['age'] ?? patient['patientAge'] ?? localPatient?['age'] ?? '').toString().trim();
    final genderStr = (vitals['gender'] ?? patient['gender'] ?? patient['patientGender'] ?? localPatient?['gender'] ?? '').toString().trim();
    final staffInfo = StaffPatientLinkService.getStaffInfoFromPatientMap(patient);

    // Only for StaffPatientLinkService.buildStaffBadge and the vital rules' fallback
    // set; every colour on this card comes from the theme (`c`).
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = context.comfort;

    return LayoutBuilder(builder: (context, constraints) {
      final isNarrow = GBreakpoint.isMobileC(constraints);
      final compact  = constraints.maxWidth < 450;

      final bpEval     = evaluateBp(vitals['bp'], isDark, colors: c);
      final tempEval   = evaluateTemp(vitals['temp'], isDark, colors: c);
      final sugarEval  = evaluateSugar(vitals['sugar'], isDark, colors: c);
      final weightEval = evaluateWeight(vitals['weight'], isDark, colors: c);
      final rawBgVal   = vitals['bloodGroup'] ?? patient['bloodGroup'];
      final effBgVal   = (rawBgVal == null || rawBgVal.toString().trim().isEmpty || rawBgVal.toString().trim().toUpperCase() == 'N/A')
          ? (localPatient?['bloodGroup'] ?? rawBgVal)
          : rawBgVal;
      final bgEval     = evaluateBloodGroup(effBgVal, isDark, colors: c);

      final clinicalVitals = [
        {
          'label': 'BP',
          'flex': 14,
          'eval': bpEval,
          'icon': Icons.favorite_rounded,
          'unit': '',
          'sub': hasDocUpdate && recBp != null && recBp.toString() != vitals['bp']?.toString() ? 'Rec: $recBp' : null,
        },
        {
          'label': 'Temp',
          'flex': 10,
          'eval': tempEval,
          'icon': Icons.thermostat_rounded,
          'unit': VitalsTempUnit.symbol(VitalsTempUnit.unitFor(vitals['temp'], storedUnit: vitals['tempUnit'])),
          'sub': hasDocUpdate && recTemp != null && recTemp.toString() != vitals['temp']?.toString()
              ? 'Rec: ${VitalsTempUnit.label(recTemp, storedUnit: recVitals['tempUnit'] ?? vitals['tempUnit'])}'
              : null,
        },
        {
          'label': 'Sugar',
          'flex': 10,
          'eval': sugarEval,
          'icon': Icons.water_drop_rounded,
          'unit': 'mg/dL',
          'sub': hasDocUpdate && recSugar != null && recSugar.toString() != vitals['sugar']?.toString() ? 'Rec: $recSugar' : null,
        },
        {
          'label': 'Weight',
          'flex': 9,
          'eval': weightEval,
          'icon': Icons.monitor_weight_rounded,
          'unit': 'kg',
          'sub': hasDocUpdate && recWeight != null && recWeight.toString() != vitals['weight']?.toString() ? 'Rec: ${recWeight}kg' : null,
        },
        {
          'label': 'Blood',
          'flex': 7,
          'eval': bgEval,
          'icon': Icons.bloodtype_rounded,
          'unit': '',
          'sub': null,
        },
      ];

      final rawSerial = (patient['serial'] ?? patient['id'] ?? '-').toString();
      final displayToken = formatDisplayToken(rawSerial);
      final rawQt = (patient['queueType'] ?? patient['status'] ?? 'zakat').toString().toUpperCase();
      final queueBadgeLabel = rawQt.contains('NON')
          ? 'NON-ZAKAT'
          : (rawQt.contains('GMWF') ? 'GMWF' : 'ZAKAT');
      final mrNo = (patient['mrNumber'] ?? patient['patientId'] ?? '').toString().trim();
      final visitCount = patient['visitCount'];

      final prescDays = (() {
        final d = patient['daysOfMedicine'] ?? patient['suggestedDays'] ?? patient['requestedDays'];
        if (d is int && d > 1) return d;
        final presc = patient['prescription'];
        if (presc is Map) {
          final pd = presc['daysOfMedicine'];
          if (pd is int && pd > 1) return pd;
        }
        return 1;
      })();

      final resolvedCnic = LocalStorageService.resolveFirstValidCnic([
        patient['patientCnic'],
        patient['cnic'],
        patient['guardianCnic'],
        mrNo.contains('_child_') ? mrNo.split('_child_').first : mrNo,
      ]);

      final demoParts = <String>[
        if (ageStr.isNotEmpty) '$ageStr y',
        if (genderStr.isNotEmpty) genderStr,
        if (resolvedCnic.isNotEmpty)
          resolvedCnic
        else if (mrNo.isNotEmpty && mrNo != rawSerial && !mrNo.toLowerCase().startsWith('unknown'))
          mrNo,
        if (visitCount is int && visitCount > 0)
          '$visitCount${visitCount == 1 ? 'st' : (visitCount == 2 ? 'nd' : (visitCount == 3 ? 'rd' : 'th'))} visit',
      ];

      final labList = (patient['labResults'] is List) ? patient['labResults'] as List : const [];
      final labSummaryText = (patient['labResultSummary'] ?? '').toString().trim().isNotEmpty
          ? patient['labResultSummary'].toString().trim()
          : (labList.isNotEmpty
              ? labList.map((e) => e is Map ? (e['name'] ?? '').toString() : e.toString()).where((s) => s.isNotEmpty).join(', ')
              : '');

      final brand = c.brand;
      return Padding(
        padding: EdgeInsets.all(isNarrow ? 10 : 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Top Identity & Actions Row ─────────────────────────────────
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Token Number Badge (solid branded anchor)
                Tooltip(
                  message: 'Full Serial: $rawSerial',
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 50, minHeight: 46),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: brand,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      displayToken,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: c.onBrand,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),

                // Patient Name, Demographics & Badges
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              patientName,
                              style: TextStyle(
                                fontSize: isNarrow ? 15 : 17,
                                fontWeight: FontWeight.w800,
                                color: c.textPrimary,
                                letterSpacing: -0.2,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: c.brandSoft,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              queueBadgeLabel,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.4,
                                color: c.brandStrong,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (demoParts.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          demoParts.join(' · '),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: c.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 6),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          if (staffInfo != null)
                            StaffPatientLinkService.buildStaffBadge(staffInfo, isDark: isDark),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: c.infoBg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: c.info.withValues(alpha: 0.35),
                                width: 1,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.event_note_rounded,
                                    size: 11,
                                    color: c.info),
                                const SizedBox(width: 4),
                                Text(
                                  'Asks for $prescDays ${prescDays == 1 ? 'day' : 'days'}',
                                  style: TextStyle(
                                    color: c.info,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (isChild && guardianName != null && guardianName.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: c.brandSoft,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: c.brand.withValues(alpha: 0.35)),
                              ),
                              child: Text(
                                'Guardian: $guardianName',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: c.brandStrong,
                                ),
                              ),
                            ),
                          if (patient['isVitalsOnly'] == true || patient['vitalsOnly'] == true)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: c.info,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.monitor_heart_rounded, size: 11, color: c.onBrand),
                                  const SizedBox(width: 4),
                                  Text(
                                    'VITALS ONLY',
                                    style: TextStyle(
                                      color: c.onBrand,
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.3,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),

                // Edit Vitals Button
                InkWell(
                  onTap: () => _showEditVitalsDialog(context, patient),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 32),
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                    decoration: BoxDecoration(
                      color: c.brandSoft,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: brand.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.edit_outlined,
                            color: brand,
                            size: 14),
                        const SizedBox(width: 5),
                        Text(
                          'Vitals',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: c.brandStrong,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Skip Button
                if (onSkipPatient != null) ...[
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: onSkipPatient,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 32),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: c.warningBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: c.warning.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.skip_next_rounded,
                              color: c.warning,
                              size: 15),
                          const SizedBox(width: 3),
                          Text(
                            'Skip',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: c.warning,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),

            const SizedBox(height: 10),

            // ── 5 Individual Vitals Cards ─────────────────────────────────
            isNarrow
                ? Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: clinicalVitals.map((v) {
                      return SizedBox(
                        width: (constraints.maxWidth - 44) / 3,
                        child: _buildVitalCell(
                          vital: v,
                          c: c,
                          compact: true,
                        ),
                      );
                    }).toList(),
                  )
                : IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (int i = 0; i < clinicalVitals.length; i++) ...[
                          if (i > 0) const SizedBox(width: 6),
                          Expanded(
                            flex: (clinicalVitals[i]['flex'] as int?) ?? 10,
                            child: _buildVitalCell(
                              vital: clinicalVitals[i],
                              c: c,
                              compact: compact,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),

            // ── Lab Result Banner (when available) ────────────────────────
            if (labSummaryText.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: c.infoBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: c.info.withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(Icons.science_outlined,
                        size: 15,
                        color: c.info),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Lab result · $labSummaryText',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      'View >',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: c.info,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    });
  }
}
