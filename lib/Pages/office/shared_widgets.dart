// lib/pages/office/shared_widgets.dart
//
// Shared form fields, pills, metric tiles, avatars and list rows for the
// Finance & HR screens. Restyled 2026-11-30 for the Office ERP look: theme
// tokens only (gmwf_ui `context.comfort`), so they follow GMWF / Nexus /
// Twilight in light and dark. Every public function keeps its signature (the
// `theme` parameters stay for the callers; colours now come from the app theme).

import 'dart:io';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppFeedback;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import '../../theme/app_theme.dart';
import '../../utils/formatters.dart';
import '../../services/image_upload_service.dart';
import '../../services/local_storage_service.dart';
import '../../widgets/bank_logo_widget.dart';
import '../../widgets/app_feedback.dart';

Widget buildFormField({
  required TextEditingController controller,
  required String label,
  required IconData icon,
  required RoleThemeData theme,
  List<TextInputFormatter>? inputFormatters,
  TextInputType? keyboardType,
  int maxLines = 1,
  ValueChanged<String>? onChanged,
  bool enabled = true,
}) {
  // Dialog/sheet form field: the app theme's inputDecorationTheme supplies the
  // fill, border, corners and label colours (follows GMWF / Nexus / Twilight).
  return Padding(
    padding: const EdgeInsets.only(bottom: Gsp.sp2 + 2),
    child: TextField(
      controller: controller,
      maxLines: maxLines,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      onChanged: onChanged,
      enabled: enabled,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, size: 18),
      ),
    ),
  );
}

Widget buildDatePickerField({
  required BuildContext context,
  required TextEditingController controller,
  required String label,
  required IconData icon,
  required RoleThemeData theme,
  VoidCallback? onChanged,
}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: Gsp.sp2 + 2),
    child: OfficeDayFirstDateField(controller: controller, label: label, icon: icon, onChanged: onChanged),
  );
}

/// Date typed and shown day-first, dd-mm-yyyy (user, 2026-12-03: never month-first).
/// [controller] still holds what the forms save: yyyy-MM-dd once the date is complete,
/// empty while it is half typed. Old values that are not a date are shown as they are.
class OfficeDayFirstDateField extends StatefulWidget {
  const OfficeDayFirstDateField({super.key, required this.controller, required this.label, required this.icon, this.onChanged});

  final TextEditingController controller;
  final String label;
  final IconData icon;
  final VoidCallback? onChanged;

  /// "2026-12-03" → "03-12-2026"; anything else unchanged.
  static String shown(String stored) {
    final s = stored.trim();
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(s);
    return m == null ? s : '${m.group(3)}-${m.group(2)}-${m.group(1)}';
  }

  /// "03-12-2026" → "2026-12-03"; null when not a whole, real date.
  static String? stored(String typed) {
    final m = RegExp(r'^(\d{2})-(\d{2})-(\d{4})$').firstMatch(typed.trim());
    if (m == null) return null;
    final d = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), y = int.parse(m.group(3)!);
    final dt = DateTime(y, mo, d);
    if (dt.year != y || dt.month != mo || dt.day != d) return null;
    return '${m.group(3)}-${m.group(2)}-${m.group(1)}';
  }

  @override
  State<OfficeDayFirstDateField> createState() => _OfficeDayFirstDateFieldState();
}

class _OfficeDayFirstDateFieldState extends State<OfficeDayFirstDateField> {
  late final TextEditingController _shown = TextEditingController(text: OfficeDayFirstDateField.shown(widget.controller.text));
  bool _writing = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_fromForm);
  }

  @override
  void didUpdateWidget(covariant OfficeDayFirstDateField old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_fromForm);
      widget.controller.addListener(_fromForm);
      _fromForm();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_fromForm);
    _shown.dispose();
    super.dispose();
  }

  // The form set a value itself (prefill, reset, a button): show it day-first.
  void _fromForm() {
    if (_writing) return;
    final form = widget.controller.text.trim();
    final mine = OfficeDayFirstDateField.stored(_shown.text) ?? '';
    if (form == mine) return;
    if (form.isEmpty && OfficeDayFirstDateField.stored(_shown.text) == null) return; // half typed
    _shown.text = OfficeDayFirstDateField.shown(form);
  }

  void _toForm(String typed) {
    _writing = true;
    widget.controller.text = OfficeDayFirstDateField.stored(typed) ?? '';
    _writing = false;
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _shown,
      keyboardType: TextInputType.number,
      inputFormatters: [DobInputFormatter()],
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: 'dd-mm-yyyy',
        prefixIcon: Icon(widget.icon, size: 18),
        suffixIcon: IconButton(
          icon: const Icon(GIcons.calendar, size: 18),
          onPressed: () async {
            final initial = DateTime.tryParse(widget.controller.text.trim()) ?? DateTime.now();
            final picked = await showGmwfDatePicker(
              context: context,
              initialDate: initial,
              firstDate: DateTime(1950),
              lastDate: DateTime.now().add(const Duration(days: 3650)),
            );
            if (picked != null) {
              _shown.text = DateFormat('dd-MM-yyyy').format(picked);
              _toForm(_shown.text);
            }
          },
        ),
      ),
      onChanged: _toForm,
    );
  }
}

Widget buildResponsiveFieldRow({
  required List<Widget> children,
  required bool isNarrow,
  double spacing = 10,
}) {
  if (isNarrow) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children.map((c) {
        Widget field = c;
        if (c is Expanded) {
          field = c.child;
        }
        return Padding(
          padding: EdgeInsets.only(bottom: spacing),
          child: field,
        );
      }).toList(),
    );
  } else {
    return Padding(
      padding: EdgeInsets.only(bottom: spacing),
      child: Row(
        children: children,
      ),
    );
  }
}

Widget buildDropdownField({
  required String label,
  required String value,
  required List<String> items,
  required ValueChanged<String?> onChanged,
  required RoleThemeData theme,
}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: Gsp.sp2 + 2),
    child: DropdownButtonFormField<String>(
      // ignore: deprecated_member_use
      value: value,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: items.map((i) {
        final isBank = label.toLowerCase().contains('bank') && !i.startsWith('+');
        return DropdownMenuItem(
          value: i,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isBank) ...[
                BankLogoWidget(bankName: i, size: 20),
                const SizedBox(width: Gsp.sp2),
              ],
              Flexible(child: Text(i, overflow: TextOverflow.ellipsis)),
            ],
          ),
        );
      }).toList(),
      onChanged: onChanged,
    ),
  );
}

void showAddCustomDialog({
  required BuildContext context,
  required String title,
  required String hint,
  required ValueChanged<String> onAdded,
  required RoleThemeData theme,
}) {
  final controller = TextEditingController();
  showDialog(
    context: context,
    builder: (ctx) {
      return AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(labelText: title, hintText: hint),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final text = controller.text.trim();
              Navigator.pop(ctx);
              onAdded(text);
            },
            child: const Text('Add'),
          ),
        ],
      );
    },
  );
}

void showCustomSnackBar(BuildContext context, String msg, {bool error = false}) {
  if (error) {
    AppFeedback.showError(context, msg);
  } else {
    AppFeedback.showSuccess(context, msg);
  }
}

// ── Readable names ──────────────────────────────────────────────────────────

final Map<String, String> _userNameCache = {};
int _userNameCacheBoxLen = -1;

/// Turns a stored "created by / performed by" value into a person's name.
/// Values that are already names are returned as they are; user ids / uids
/// are looked up in the local users box. Never shows a raw uid when a name
/// is known.
String financeUserName(String? raw) {
  final v = (raw ?? '').trim();
  if (v.isEmpty) return '—';
  if (!Hive.isBoxOpen(LocalStorageService.usersBox)) return v;
  try {
    final box = Hive.box(LocalStorageService.usersBox);
    if (box.length != _userNameCacheBoxLen) {
      _userNameCache.clear();
      _userNameCacheBoxLen = box.length;
    }
    final cached = _userNameCache[v];
    if (cached != null) return cached;

    String? nameOf(dynamic u) {
      if (u is! Map) return null;
      for (final k in const ['name', 'fullName', 'displayName', 'username', 'userName']) {
        final n = (u[k] ?? '').toString().trim();
        if (n.isNotEmpty) return n;
      }
      return null;
    }

    String? found = nameOf(box.get(v)) ?? nameOf(box.get('user:$v'));
    if (found == null && !v.contains(' ')) {
      for (final u in box.values) {
        if (u is! Map) continue;
        final id = (u['uid'] ?? u['id'] ?? u['userId'] ?? '').toString().trim();
        final email = (u['email'] ?? '').toString().trim().toLowerCase();
        if (id == v || (email.isNotEmpty && email == v.toLowerCase())) {
          found = nameOf(u);
          break;
        }
      }
    }
    return _userNameCache[v] = found ?? v;
  } catch (_) {
    return v;
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// SHARED REDESIGN COMPONENTS
// These back Attendance, Payroll, Employees, and Audit Trail so status
// colors, metric styling, and row layout stay identical across screens.
// ═══════════════════════════════════════════════════════════════════════════

// ── Status vocabulary ───────────────────────────────────────────────────────
// Fixed 5-tone semantic vocabulary, mapped onto the theme's status colours:
//   success -> present / paid / created / approved
//   warning -> leave / unpaid / pending
//   accent  -> holiday / off / info (brand)
//   pro     -> transfer / update / informational secondary actions (info)
//   danger  -> absent / void / delete
enum StatusPillVariant { success, warning, accent, pro, danger }

Color _statusPillColor(StatusPillVariant variant, GComfortColors c) {
  switch (variant) {
    case StatusPillVariant.success:
      return c.success;
    case StatusPillVariant.warning:
      return c.warning;
    case StatusPillVariant.accent:
      return c.brand;
    case StatusPillVariant.pro:
      return c.info;
    case StatusPillVariant.danger:
      return c.danger;
  }
}

/// A small coloured pill for status/state.
///
/// `filled: false` (default) = tinted chip, used for row-level status
/// (e.g. "Unpaid", "Archived", audit action tags).
/// `filled: true` = solid chip, used for the "active" state in a segmented
/// control (e.g. the Attendance status group).
Widget buildStatusPill({
  required String label,
  required StatusPillVariant variant,
  required RoleThemeData theme,
  IconData? icon,
  bool filled = false,
}) {
  return Builder(builder: (context) {
    final c = context.comfort;
    final color = _statusPillColor(variant, c);
    final fg = filled ? c.onBrand : color;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 2),
      decoration: BoxDecoration(
        color: filled ? color : color.withValues(alpha: 0.12),
        borderRadius: Gr.chip,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: fg),
            const SizedBox(width: Gsp.sp1),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GText.caption(fg).copyWith(fontSize: 10.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  });
}

// ── Metric card ──────────────────────────────────────────────────────────────
/// Compact figure tile: small muted label above, number below, flat bordered
/// surface. (New screens use OfficeErpStatStrip; this stays for callers.)
Widget buildMetricCard({
  required String label,
  required String value,
  required RoleThemeData theme,
  Color? valueColor,
  String? caption,
}) {
  return Builder(builder: (context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(Gr.r3),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GText.body1Bold(valueColor ?? c.textPrimary).copyWith(fontSize: 17, fontFeatures: const [FontFeature.tabularFigures()]),
          ),
          if (caption != null) Text(caption, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
        ],
      ),
    );
  });
}

/// Row of metric cards separated by a thin rule.
Widget buildMetricCardRow({
  required List<Widget> cards,
  required RoleThemeData theme,
}) {
  return Builder(builder: (context) {
    final c = context.comfort;
    final children = <Widget>[];
    for (var i = 0; i < cards.length; i++) {
      children.add(Expanded(child: cards[i]));
      if (i != cards.length - 1) {
        children.add(Container(width: 1, height: 40, margin: const EdgeInsets.symmetric(horizontal: Gsp.sp2), color: c.border));
      }
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: children);
  });
}

// ── Initials avatar ──────────────────────────────────────────────────────────
Widget buildInitialsAvatar({
  required BuildContext context,
  required String name,
  required RoleThemeData theme,
  double radius = 20,
  String? imageUrl,
  String? imagePath,
  String? gender,
}) {
  final c = context.comfort;
  bool hasLocal = false;
  if (!kIsWeb && imagePath != null && imagePath.isNotEmpty) {
    try {
      hasLocal = File(imagePath).existsSync();
    } catch (_) {
      hasLocal = false;
    }
  }
  final hasRemote = imageUrl != null && imageUrl.isNotEmpty;
  Uint8List? base64Bytes;
  if (hasRemote) {
    base64Bytes = ImageUploadService.decodeBase64ToBytes(imageUrl);
  }

  final isFemale = gender?.toLowerCase() == 'female';
  final isMale = gender?.toLowerCase() == 'male';
  final bg = isFemale ? c.accentSoft : (isMale ? c.infoBg : c.brandSoft);

  Widget buildGenderFallback() {
    if (isFemale || isMale) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: bg,
        child: Icon(GIcons.profile, size: radius * 1.1, color: isFemale ? c.accent : c.info),
      );
    }
    return CircleAvatar(
      radius: radius,
      backgroundColor: c.brandSoft,
      child: Text(
        (name.isNotEmpty && name.trim() != '.') ? name.trim()[0].toUpperCase() : '?',
        style: TextStyle(color: c.brand, fontWeight: FontWeight.bold, fontSize: radius * 0.77, fontFamilyFallback: const ['Noori']),
      ),
    );
  }

  if (hasLocal || hasRemote) {
    ImageProvider imageProvider;
    if (hasLocal && !kIsWeb) {
      imageProvider = FileImage(File(imagePath!));
    } else if (base64Bytes != null) {
      imageProvider = MemoryImage(base64Bytes);
    } else {
      imageProvider = NetworkImage(imageUrl!);
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Container(
        width: radius * 2,
        height: radius * 2,
        color: bg,
        child: Image(
          image: imageProvider,
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) => buildGenderFallback(),
        ),
      ),
    );
  }

  return buildGenderFallback();
}

// ── List row ─────────────────────────────────────────────────────────────────
/// Dense bordered row (bottom rule, no card): leading + title/subtitle on the
/// left, one key figure on the right, optional muted detail line and status
/// pill next to the title.
Widget buildListRow({
  required RoleThemeData theme,
  required String title,
  String? subtitle,
  String? secondaryDetail,
  Widget? leading,
  Widget? trailing,
  Widget? statusPill,
  VoidCallback? onTap,
}) {
  return Builder(builder: (context) {
    final c = context.comfort;
    return InkWell(
      onTap: onTap,
      hoverColor: c.textPrimary.withValues(alpha: 0.04),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: Gsp.sp2 + 2, horizontal: Gsp.sp1),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: c.border)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (leading != null) ...[leading, const SizedBox(width: Gsp.sp3)],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          style: GText.body2Bold(c.textPrimary).copyWith(fontFamilyFallback: const ['Noori']),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (statusPill != null) ...[const SizedBox(width: Gsp.sp2), statusPill],
                    ],
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle, style: GText.caption(c.textSecondary)),
                  ],
                  if (secondaryDetail != null) ...[
                    const SizedBox(height: 2),
                    Text(secondaryDetail, style: GText.caption(c.textMuted)),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: Gsp.sp3), trailing],
          ],
        ),
      ),
    );
  });
}
