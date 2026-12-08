// lib/pages/madrassa/views/audit_log_view.dart
//
// Madrassa audit log: a dense list of every recorded change (table rows on
// desktop, compact two-line rows on phones), loaded 20 at a time from Firestore.

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import '../../../design/design_system.dart';
import '../widgets/madrassa_erp.dart';
import '../madrassa_strings.dart';

/// Icon and theme tone for an audit entry type (also used by the overview).
(IconData, Color) madrassaActivityLook(BuildContext context, String type) {
  final c = context.comfort;
  switch (type) {
    case 'ptm_reschedule':
      return (GIcons.event, c.danger);
    case 'daily_log_edit':
      return (GIcons.edit, c.brand);
    case 'status_change':
      return (GIcons.sync, c.warning);
    case 'config_change':
      return (GIcons.settings, c.info);
    case 'student_enrollment':
      return (GIcons.memberAdd, c.success);
    case 'student_edit':
      return (GIcons.edit, c.brand);
    case 'csv_export':
      return (GIcons.download, c.info);
    case 'csv_import':
      return (GIcons.upload, c.info);
    default:
      return (GIcons.info, c.brand);
  }
}

class AuditLogView extends StatefulWidget {
  final String branchId;
  const AuditLogView({super.key, required this.branchId});

  @override
  State<AuditLogView> createState() => _AuditLogViewState();
}

class _AuditLogViewState extends State<AuditLogView> {
  final List<DocumentSnapshot> _logs = [];
  bool _isLoading = false;
  bool _hasMore = true;
  DocumentSnapshot? _lastDocument;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _loadMoreLogs();
    _scrollController.addListener(() {
      if (_scrollController.position.pixels >= _scrollController.position.maxScrollExtent - 200) {
        _loadMoreLogs();
      }
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadMoreLogs() async {
    if (_isLoading || !_hasMore) return;

    setState(() {
      _isLoading = true;
    });

    try {
      Query query = FirebaseFirestore.instance
          .collection('branches')
          .doc(widget.branchId)
          .collection('madrassa_audit_logs')
          .orderBy('timestamp', descending: true)
          .limit(20);

      if (_lastDocument != null) {
        query = query.startAfterDocument(_lastDocument!);
      }

      final querySnapshot = await query.get();

      if (querySnapshot.docs.length < 20) {
        _hasMore = false;
      }

      if (querySnapshot.docs.isNotEmpty) {
        _lastDocument = querySnapshot.docs.last;
        if (mounted) {
          setState(() {
            _logs.addAll(querySnapshot.docs);
          });
        }
      }
    } catch (e) {
      debugPrint('Error loading audit logs: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  String _formatRelativeTime(DateTime dateTime) {
    final now = DateTime.now();
    final difference = now.difference(dateTime);

    if (difference.inSeconds < 60) {
      return 'Just now';
    } else if (difference.inMinutes < 60) {
      final minutes = difference.inMinutes;
      return '$minutes minute${minutes == 1 ? '' : 's'} ago';
    } else if (difference.inHours < 24) {
      final hours = difference.inHours;
      return '$hours hour${hours == 1 ? '' : 's'} ago';
    } else if (difference.inDays == 1) {
      return 'Yesterday';
    } else if (difference.inDays < 7) {
      final days = difference.inDays;
      return '$days day${days == 1 ? '' : 's'} ago';
    } else {
      return DateFormat('yyyy-MM-dd').format(dateTime);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final narrow = MadrassaErp.narrow(context);
    final urdu = context.isUrdu;

    Widget body;
    if (_logs.isEmpty && _isLoading) {
      body = GmwfLoading(message: context.isUrdu ? 'ریکارڈ لوڈ ہو رہا ہے…' : 'Loading the audit log…');
    } else if (_logs.isEmpty) {
      body = Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(GIcons.history, size: 36, color: c.textMuted),
          const SizedBox(height: Gsp.sp2),
          Text(context.l.noData, style: GText.body2(c.textMuted)),
        ]),
      );
    } else {
      body = ListView.separated(
        controller: _scrollController,
        padding: EdgeInsets.zero,
        itemCount: _logs.length + (_hasMore ? 1 : 0),
        separatorBuilder: (_, _) => Divider(height: 1, color: c.border),
        itemBuilder: (context, index) {
          if (index == _logs.length) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: Gsp.sp4),
              child: Center(
                child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
              ),
            );
          }
          final log = _logs[index].data() as Map<String, dynamic>? ?? {};
          return narrow ? _phoneRow(context, log) : _tableRow(context, log);
        },
      );
    }

    final card = MadrassaErpCard(
      title: urdu ? 'تمام تبدیلیاں' : 'All changes',
      subtitle: urdu ? 'نئی سب سے پہلے · ${_logs.length} دکھائی گئیں' : 'Newest first · ${_logs.length} shown',
      actions: [
        if (_isLoading && _logs.isNotEmpty)
          SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
      ],
      toolbar: narrow ? null : _tableHeader(context),
      child: body,
    );

    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        foregroundColor: c.textPrimary,
        elevation: 0,
        toolbarHeight: 48,
        titleSpacing: 0,
        shape: Border(bottom: BorderSide(color: c.border)),
        title: Text(context.l.auditLog, style: GText.body1Bold(c.textPrimary).copyWith(fontFamilyFallback: const ['Noori'])),
      ),
      body: DefaultTextStyle.merge(
        style: const TextStyle(fontFamilyFallback: ['Noori']),
        child: Padding(
          padding: EdgeInsets.all(narrow ? Gsp.sp2 : Gsp.sp4),
          child: card,
        ),
      ),
    );
  }

  ({String editor, String role, String message, String type, DateTime? time}) _read(Map<String, dynamic> log) {
    final timestampObj = log['timestamp'];
    DateTime? timestamp;
    if (timestampObj is Timestamp) {
      timestamp = timestampObj.toDate();
    } else if (timestampObj is String) {
      timestamp = DateTime.tryParse(timestampObj);
    }
    return (
      editor: (log['editor'] ?? 'System').toString(),
      role: (log['role'] ?? '').toString(),
      message: (log['message'] ?? '').toString(),
      type: (log['type'] ?? '').toString(),
      time: timestamp,
    );
  }

  Widget _typeIcon(BuildContext context, String type) {
    final (icon, color) = madrassaActivityLook(context, type);
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(7)),
      child: Icon(icon, size: 14, color: color),
    );
  }

  static const double _whenW = 150;
  static const double _whoW = 200;

  Widget _tableHeader(BuildContext context) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final style = GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w700, fontFamilyFallback: const ['Noori']);
    return Row(children: [
      const SizedBox(width: 26 + Gsp.sp3),
      SizedBox(width: _whenW, child: Text(urdu ? 'وقت' : 'When', style: style)),
      SizedBox(width: _whoW, child: Text(urdu ? 'کس نے' : 'Who', style: style)),
      Expanded(child: Text(urdu ? 'تفصیل' : 'What changed', style: style)),
    ]);
  }

  Widget _tableRow(BuildContext context, Map<String, dynamic> raw) {
    final c = context.comfort;
    final e = _read(raw);
    final row = Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 7),
        child: Row(children: [
          _typeIcon(context, e.type),
          const SizedBox(width: Gsp.sp3),
          SizedBox(
            width: _whenW,
            child: Text(e.time == null ? '—' : _formatRelativeTime(e.time!),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary)),
          ),
          SizedBox(
            width: _whoW,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              MadrassaUrduAwareText(e.editor, color: c.textPrimary, size: 13),
              if (e.role.isNotEmpty)
                Text(e.role, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted).copyWith(fontSize: 11)),
            ]),
          ),
          Expanded(
            child: Text(e.message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GText.body2(c.textPrimary).copyWith(fontSize: 12.5, height: 1.35, fontFamilyFallback: const ['Noori'])),
          ),
        ]),
      );
    if (e.time == null) return row;
    return Tooltip(
      message: DateFormat('dd-MM-yyyy, h:mm a').format(e.time!),
      waitDuration: const Duration(milliseconds: 600),
      child: row,
    );
  }

  Widget _phoneRow(BuildContext context, Map<String, dynamic> raw) {
    final c = context.comfort;
    final e = _read(raw);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 7),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _typeIcon(context, e.type),
        const SizedBox(width: Gsp.sp2 + 2),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Flexible(child: MadrassaUrduAwareText(e.editor, color: c.textPrimary, size: 12.5)),
              if (e.role.isNotEmpty) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Text(e.role,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted).copyWith(fontSize: 11)),
                ),
              ],
              const Spacer(),
              if (e.time != null) Text(_formatRelativeTime(e.time!), style: GText.caption(c.textMuted).copyWith(fontSize: 11)),
            ]),
            Text(e.message,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: GText.body2(c.textSecondary).copyWith(fontSize: 12, height: 1.35, fontFamilyFallback: const ['Noori'])),
          ]),
        ),
      ]),
    );
  }
}
