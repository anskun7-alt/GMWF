import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import '../utils/madrassa_local_storage.dart';
import '../../../../widgets/app_feedback.dart';
import '../madrassa_strings.dart';
import '../widgets/madrassa_erp.dart';

void showChangeStudentBranchDialog(
  BuildContext context, {
  required Map<String, dynamic> student,
  required String currentBranch,
  required String username,
  required String role,
  VoidCallback? onTransferred,
}) {
  final studentName = (student['name'] ?? 'Student').toString();
  final rollNumber = (student['rollNumber'] ?? '-').toString();
  final studentId = (student['id'] ?? student['studentId'] ?? '').toString();
  final initialBranch = MadrassaLocalStorage.normalizeBranch(
    (student['branchId'] ?? student['branch'] ?? currentBranch).toString(),
  );

  final availableBranches = MadrassaLocalStorage.getAvailableBranchesForSelection();
  String selectedBranch = initialBranch;
  if (!availableBranches.any((b) => b['id'] == selectedBranch) && availableBranches.isNotEmpty) {
    selectedBranch = availableBranches.first['id']!;
  }

  bool isTransferring = false;
  String? errorMessage;

  showDialog(
    context: context,
    barrierDismissible: !isTransferring,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setDs) {
        final c = context.comfort;

        final theme = Theme.of(context);
        return Theme(
          // Urdu names and labels fall back to Noori Nastaliq.
          data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
          child: AlertDialog(
          backgroundColor: c.surface,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: c.border)),
          titlePadding: const EdgeInsetsDirectional.fromSTEB(18, 18, 18, 10),
          contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
          actionsPadding: const EdgeInsetsDirectional.fromSTEB(18, 10, 18, 14),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: c.brandSoft,
                  borderRadius: MadrassaErp.radius,
                ),
                child: Icon(
                  Icons.swap_horiz_rounded,
                  color: c.brand,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.isUrdu ? 'طالب علم کی برانچ تبدیل کریں' : 'Change Student Branch',
                      style: context.urduStyle(
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      context.isUrdu ? 'صرف ہیڈ کوارٹر مینیجر (HQ Manager)' : 'HQ Manager Authorization',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: c.brand,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Student info card
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.surfaceSunken,
                    borderRadius: MadrassaErp.radius,
                    border: Border.all(color: c.border),
                  ),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 18,
                        backgroundColor: c.brandSoft,
                        child: (studentName.isEmpty || MadrassaErp.isUrduText(studentName))
                            ? Icon(Icons.person_rounded, size: 20, color: c.brand)
                            : Text(
                                studentName[0].toUpperCase(),
                                style: TextStyle(color: c.brand, fontWeight: FontWeight.bold, fontSize: 15),
                              ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            MadrassaUrduAwareText(studentName, color: c.textPrimary, size: 14),
                            const SizedBox(height: 2),
                            Text(
                              'Roll #: $rollNumber • ${student['class'] ?? 'Hifz'}',
                              style: TextStyle(fontSize: 12, color: c.textMuted),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: c.warning.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          initialBranch.toUpperCase(),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: c.warning,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // Destination branch selector
                Text(
                  context.isUrdu ? 'نئی برانچ منتخب کریں:' : 'Select Target Branch:',
                  style: context.urduStyle(
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 8),

                Container(
                  decoration: BoxDecoration(
                    color: c.surfaceSunken,
                    borderRadius: MadrassaErp.radius,
                    border: Border.all(
                      color: c.border,
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: selectedBranch,
                      isExpanded: true,
                      dropdownColor: c.surface,
                      icon: Icon(Icons.arrow_drop_down_rounded, color: c.brand),
                      items: availableBranches.map((b) {
                        final isCurrent = b['id'] == initialBranch;
                        return DropdownMenuItem<String>(
                          value: b['id']!,
                          child: Row(
                            children: [
                              Icon(
                                Icons.apartment_rounded,
                                size: 16,
                                color: isCurrent ? c.textMuted : c.brand,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  b['name']! + (isCurrent ? ' (Current / موجودہ)' : ''),
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: isCurrent ? FontWeight.normal : FontWeight.bold,
                                    color: isCurrent ? c.textMuted : c.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                      onChanged: isTransferring
                          ? null
                          : (val) {
                              if (val != null) {
                                setDs(() {
                                  selectedBranch = val;
                                  errorMessage = null;
                                });
                              }
                            },
                    ),
                  ),
                ),

                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.brandSoft,
                    borderRadius: MadrassaErp.radius,
                    border: Border.all(color: c.brand.withValues(alpha: 0.2)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline_rounded, size: 16, color: c.brand),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          context.isUrdu
                              ? 'طالب علم صرف نئی برانچ میں نظر آئے گا۔ حفظ کی لائنیں، پارہ اور قاعدہ کا سبق ساتھ رہیں گے؛ پرانی برانچ کا ریکارڈ حذف نہیں ہوگا، صرف منتقل شدہ لکھا جائے گا۔'
                              : 'The student will appear only in the new branch. Lines memorised, para and qaida lesson go with him; the old branch record is kept and marked "transferred", not deleted.',
                          style: context.urduStyle(
                            style: TextStyle(
                              fontSize: 11.5,
                              color: c.brand,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                if (errorMessage != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    errorMessage!,
                    style: TextStyle(color: c.danger, fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            OutlinedButton(
              style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 36)),
              onPressed: isTransferring ? null : () => Navigator.pop(ctx),
              child: Text(context.l.cancel, style: context.urduStyle()),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(0, 36),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              onPressed: isTransferring
                  ? null
                  : () async {
                      if (selectedBranch == initialBranch) {
                        setDs(() => errorMessage = context.isUrdu
                            ? 'براہ کرم کوئی مختلف برانچ منتخب کریں'
                            : 'Please select a different branch to transfer');
                        return;
                      }

                      setDs(() {
                        isTransferring = true;
                        errorMessage = null;
                      });

                      try {
                        await MadrassaLocalStorage.transferStudentBranch(
                          oldBranch: initialBranch,
                          newBranch: selectedBranch,
                          studentId: studentId,
                          studentData: student,
                          editorUsername: username,
                          editorRole: role,
                        );

                        if (ctx.mounted) {
                          Navigator.pop(ctx);
                          AppFeedback.showSuccess(
                            context,
                            context.isUrdu
                                ? 'طالب علم کی برانچ کامیابی سے تبدیل ہو گئی'
                                : 'Student transferred to ${selectedBranch.toUpperCase()} successfully!',
                            subtitle: 'Study progress kept; the old branch record is marked "transferred".',
                          );
                          onTransferred?.call();
                        }
                      } catch (e) {
                        if (ctx.mounted) {
                          setDs(() {
                            isTransferring = false;
                            errorMessage = 'Failed to transfer: $e';
                          });
                        }
                      }
                    },
              icon: isTransferring
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand),
                    )
                  : const Icon(Icons.check_circle_outline_rounded, size: 16),
              label: Text(
                context.isUrdu ? 'برانچ تبدیل کریں' : 'Transfer Student',
                style: context.urduStyle(
                  style: TextStyle(fontWeight: FontWeight.bold, color: c.onBrand),
                ),
              ),
            ),
          ],
          ),
        );
      },
    ),
  );
}
