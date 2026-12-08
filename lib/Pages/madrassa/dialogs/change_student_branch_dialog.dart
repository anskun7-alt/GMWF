import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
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
          child: GmwfDialog(
          icon: Icons.swap_horiz_rounded,
          title: context.isUrdu ? 'طالب علم کی برانچ تبدیل کریں' : 'Change Student Branch',
          subtitle: context.isUrdu ? 'صرف ہیڈ کوارٹر مینیجر (HQ Manager)' : 'HQ Manager Authorization',
          maxWidth: 460,
          // Same as the old Cancel button: no closing while the transfer runs.
          showClose: !isTransferring,
          onClose: () => Navigator.pop(ctx),
          body: Column(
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

                GmwfSelect<String>(
                  label: context.isUrdu ? 'برانچ' : 'Branch',
                  showLabel: false,
                  icon: Icons.apartment_rounded,
                  value: selectedBranch,
                  enabled: !isTransferring,
                  items: [
                    for (final b in availableBranches)
                      GmwfSelectItem<String>(
                        b['id']!,
                        b['name']! + (b['id'] == initialBranch ? ' (Current / موجودہ)' : ''),
                        icon: Icons.apartment_rounded,
                      ),
                  ],
                  onChanged: (val) {
                    setDs(() {
                      selectedBranch = val;
                      errorMessage = null;
                    });
                  },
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
          actions: [
            TextButton(
              onPressed: isTransferring ? null : () => Navigator.pop(ctx),
              child: Text(context.l.cancel, style: context.urduStyle()),
            ),
            GmwfPrimaryButton(
              label: context.isUrdu ? 'برانچ تبدیل کریں' : 'Transfer Student',
              icon: Icons.check_circle_outline_rounded,
              busy: isTransferring,
              onPressed: () async {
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
            ),
          ],
          ),
        );
      },
    ),
  );
}
