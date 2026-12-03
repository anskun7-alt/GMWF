// lib/pages/notification_screen.dart

import 'package:gmwf/utils/formatters.dart' show DateInputFormatter;
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:cloud_firestore/cloud_firestore.dart';

import '../services/local_storage_service.dart';
import '../services/cloud_messaging_service.dart';
import '../services/auto_update_service.dart';
import '../widgets/notification_bell_popover.dart';
import 'request.dart';
import 'home/home_module_host.dart';

class NotificationScreen extends StatefulWidget {
  final String branchId;
  final String userId;
  final String role; // admin, supervisor, doctor, receptionist, dispenser, cashier, guardian, etc.
  final bool embedded;
  final void Function(Map<String, dynamic> requestData)? onOpenRequest;
  final VoidCallback? onViewAllRequests;

  const NotificationScreen({
    super.key,
    required this.branchId,
    required this.userId,
    required this.role,
    this.embedded = false,
    this.onOpenRequest,
    this.onViewAllRequests,
  });

  @override
  State<NotificationScreen> createState() => _NotificationScreenState();
}

class _NotificationScreenState extends State<NotificationScreen> {
  late final Future<void> _notificationsBoxReady = _initBoxes();
  final TextEditingController _messageController = TextEditingController();
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();

  String? _selectedReceiverId;
  String? _selectedReceiverRole;
  String _filterStatus = 'all'; // 'all' | 'unread'
  String _searchQuery = '';

  /// Selected row in the feed table (
:key notification, :id request).
  String? _selectedKey;

  /// Show / hide filter on the category column (remembered on this PC).
  Set<String> _hiddenCategories = OfficeErpPickFilter.loadHidden('notifications_category');

  Future<void> _initBoxes() async {
    await LocalStorageService.openBoxSafe(LocalStorageService.notificationsBox);
    await NotificationBellHelper.ensureInitialized(branchId: widget.branchId);
  }

  void _navigateToRequest(Map<String, dynamic> reqData) {
    final reqId = (reqData['requestId'] ?? reqData['id'])?.toString();
    RequestPage.focusRequest(reqId);
    if (widget.onOpenRequest != null) {
      widget.onOpenRequest!(reqData);
      return;
    }
    final reqBranch = (reqData['branchId'] ?? widget.branchId).toString();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => RequestPage(
          branchId: reqBranch.isNotEmpty ? reqBranch : widget.branchId,
          isSupervisor: true,
          initialRequestId: reqId,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _messageController.dispose();
    _titleController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  /// Check whether an item is scoped to the current user, role, or branch
  bool _isItemForCurrentUser(Map<String, dynamic> item) {
    final currentRole = widget.role.toLowerCase().trim();

    // RULE: Madrassa-related users do NOT receive any notifications
    if (currentRole.contains('madrassa') ||
        currentRole.contains('guardian') ||
        currentRole.contains('parent') ||
        currentRole == 'teacher') {
      return false;
    }

    final isSuperOrAdmin = currentRole == 'superadmin' ||
        currentRole == 'admin' ||
        currentRole == 'manager' ||
        currentRole == 'hq manager' ||
        currentRole == 'hqmanager' ||
        currentRole == 'ceo' ||
        currentRole == 'chairman' ||
        currentRole == 'developer';

    // 1. User ID targeting
    final receiverId = (item['targetUserId'] ?? item['receiverId'] ?? item['userId'] ?? '').toString().trim();
    if (receiverId.isNotEmpty && receiverId.toLowerCase() != 'all') {
      if (widget.userId.isNotEmpty && widget.userId.toLowerCase() != receiverId.toLowerCase()) {
        return false;
      }
    }

    final targetUserIds = item['targetUserIds'] ?? item['receiverIds'];
    if (targetUserIds is List && targetUserIds.isNotEmpty) {
      if (widget.userId.isNotEmpty) {
        final matches = targetUserIds.any((u) => u.toString().toLowerCase() == widget.userId.toLowerCase());
        if (!matches) return false;
      }
    }

    // 2. Role targeting
    final targetRole = (item['targetRole'] ?? item['receiverRole'] ?? item['role'] ?? '').toString().trim().toLowerCase();
    if (targetRole.isNotEmpty && targetRole != 'all') {
      if (!isSuperOrAdmin) {
        if (targetRole != currentRole) {
          final roleMatches = (targetRole == 'guardian' && currentRole.contains('parent')) ||
              (targetRole == 'finance' && (currentRole == 'cashier' || currentRole == 'accountant')) ||
              (targetRole == 'cashier' && currentRole.contains('cashier')) ||
              (targetRole == 'doctor' && currentRole.contains('doctor')) ||
              (targetRole == 'receptionist' && currentRole.contains('reception')) ||
              (targetRole == 'teacher' && currentRole.contains('teacher'));
          if (!roleMatches) return false;
        }
      }
    }

    final targetRoles = item['targetRoles'];
    if (targetRoles is List && targetRoles.isNotEmpty) {
      if (!isSuperOrAdmin) {
        final matches = targetRoles.any((r) {
          final rClean = r.toString().toLowerCase().trim();
          return rClean == currentRole ||
              (rClean == 'finance' && (currentRole == 'cashier' || currentRole == 'accountant')) ||
              (rClean == 'guardian' && currentRole.contains('parent'));
        });
        if (!matches) return false;
      }
    }

    // 3. Branch targeting
    final notifBranch = (item['branchId'] ?? item['branch_id'] ?? '').toString().trim().toLowerCase();
    if (notifBranch.isNotEmpty && notifBranch != 'all' && notifBranch != 'global') {
      if (widget.branchId.isNotEmpty && widget.branchId != 'all' && widget.branchId != 'global') {
        if (!isSuperOrAdmin && widget.branchId.toLowerCase() != notifBranch) {
          return false;
        }
      }
    }

    return true;
  }

  /// Mark single notification as seen locally
  Future<void> _markAsSeen(String id, Map<String, dynamic> item) async {
    if (item['seen'] == true) return;
    try {
      final box = Hive.box(LocalStorageService.notificationsBox);
      final updated = Map<String, dynamic>.from(item);
      updated['seen'] = true;
      await box.put(id, LocalStorageService.sanitize(updated));
    } catch (e) {
      debugPrint('[Notifications] _markAsSeen error: $e');
    }
  }

  /// Mark all notifications as seen
  Future<void> _markAllAsSeen() async {
    try {
      final box = Hive.box(LocalStorageService.notificationsBox);
      for (final key in box.keys) {
        final raw = box.get(key);
        if (raw is Map && raw['seen'] != true) {
          final updated = Map<String, dynamic>.from(raw);
          updated['seen'] = true;
          await box.put(key, LocalStorageService.sanitize(updated));
        }
      }
      if (mounted) {
        AppToast.showSnackBar(context, 
          const SnackBar(content: Text('All notifications marked as read.')),
        );
      }
    } catch (e) {
      debugPrint('[Notifications] _markAllAsSeen error: $e');
    }
  }

  /// Delete single notification
  Future<void> _deleteNotification(String id) async {
    try {
      final box = Hive.box(LocalStorageService.notificationsBox);
      await box.delete(id);
    } catch (e) {
      debugPrint('[Notifications] _deleteNotification error: $e');
    }
  }

  /// Clear all notifications
  Future<void> _clearAllNotifications() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => _erpDialog(
        ctx,
        icon: Icons.delete_sweep_outlined,
        tone: ctx.comfort.danger,
        title: 'Clear All Notifications?',
        maxWidth: 440,
        onClose: () => Navigator.of(ctx).pop(false),
        body: Text('This will remove notification history on this device.', style: GText.body2(ctx.comfort.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: ctx.comfort.danger,
              foregroundColor: ctx.comfort.onBrand,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Clear All'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        final box = Hive.box(LocalStorageService.notificationsBox);
        await box.clear();
        if (mounted) {
          AppToast.showSnackBar(context, 
            const SnackBar(content: Text('All notifications cleared.')),
          );
        }
      } catch (e) {
        debugPrint('[Notifications] _clearAllNotifications error: $e');
      }
    }
  }

  /// Send notification locally and enqueue for server sync
  Future<void> _sendNotification() async {
    final title = _titleController.text.trim();
    final message = _messageController.text.trim();
    if (message.isEmpty) return;

    final notifId = 'notif_${DateTime.now().millisecondsSinceEpoch}_${const Uuid().v4().substring(0, 6)}';
    final payload = {
      'id': notifId,
      'title': title.isNotEmpty ? title : 'Alert',
      'message': message,
      'category': _selectedReceiverRole != null && _selectedReceiverRole != 'all'
          ? '${_selectedReceiverRole!.toUpperCase()} ALERT'
          : 'GENERAL ALERT',
      'senderId': widget.userId,
      'senderRole': widget.role,
      'targetUserId': _selectedReceiverId ?? 'all',
      'targetRole': _selectedReceiverRole ?? 'all',
      'receiverId': _selectedReceiverId ?? 'all',
      'receiverRole': _selectedReceiverRole ?? 'all',
      'branchId': widget.branchId,
      'seen': false,
      'timestamp': DateTime.now().toIso8601String(),
      'status': 'sent',
    };

    // 1. Save locally to notifications box
    if (Hive.isBoxOpen(LocalStorageService.notificationsBox)) {
      final box = Hive.box(LocalStorageService.notificationsBox);
      await box.put(notifId, LocalStorageService.sanitize(payload));
    }

    // 2. Enqueue for background upload to server
    await LocalStorageService.enqueueSync({
      'type': 'send_notification',
      'branchId': widget.branchId,
      'localId': notifId,
      'data': payload,
    });

    _titleController.clear();
    _messageController.clear();
    _selectedReceiverId = null;
    _selectedReceiverRole = null;
    if (mounted) Navigator.pop(context);
  }

  void _showSendDialog() {
    showDialog(
      context: context,
      builder: (ctx) => _erpDialog(
        ctx,
        icon: Icons.send_rounded,
        tone: ctx.comfort.brand,
        title: 'Send Targeted Notification',
        body: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _titleController,
                decoration: const InputDecoration(
                  labelText: 'Title (Optional)',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: _selectedReceiverRole,
                hint: const Text('Target Audience / Role'),
                items: const [
                  DropdownMenuItem(value: 'all', child: Text('All Users & Roles')),
                  DropdownMenuItem(value: 'cashier', child: Text('Cashiers / Finance')),
                  DropdownMenuItem(value: 'doctor', child: Text('Doctors')),
                  DropdownMenuItem(value: 'receptionist', child: Text('Receptionists')),
                  DropdownMenuItem(value: 'dispenser', child: Text('Dispensary Staff')),
                  DropdownMenuItem(value: 'supervisor', child: Text('Supervisors & Admins')),
                ],
                onChanged: (val) => setState(() => _selectedReceiverRole = val),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _messageController,
                decoration: const InputDecoration(
                  labelText: 'Notification Message *',
                ),
                maxLines: 3,
              ),
            ],
          ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _sendNotification,
            child: const Text('Send Alert'),
          ),
        ],
      ),
    );
  }

  void _showHolidayBroadcastDialog() {
    final holidayTitleCtrl = TextEditingController(text: '🏖️ Madrassa Holiday Announcement');
    final holidayMsgCtrl = TextEditingController(text: 'Dear Parents, please note that Madrassa will remain closed tomorrow due to an official holiday.');
    final holidayDateCtrl = TextEditingController(text: DateTime.now().add(const Duration(days: 1)).toIso8601String().split('T').first);

    showDialog(
      context: context,
      builder: (ctx) => _erpDialog(
        ctx,
        icon: Icons.campaign_rounded,
        tone: ctx.comfort.warning,
        title: 'Broadcast Holiday Alert',
        subtitle: 'This will broadcast an instant push notification to ALL guardians across the branch.',
        body: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: holidayTitleCtrl,
                decoration: const InputDecoration(
                  labelText: 'Announcement Title',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: holidayDateCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [DateInputFormatter()], // dashes added automatically
                decoration: const InputDecoration(
                  labelText: 'Holiday Date (YYYY-MM-DD)',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: holidayMsgCtrl,
                decoration: const InputDecoration(
                  labelText: 'Message for Parents',
                ),
                maxLines: 3,
              ),
            ],
          ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.send_rounded, size: 18),
            label: const Text('Broadcast Now'),
            onPressed: () async {
              final title = holidayTitleCtrl.text.trim();
              final msg = holidayMsgCtrl.text.trim();
              final date = holidayDateCtrl.text.trim();
              if (msg.isEmpty) return;

              final nav = Navigator.of(ctx);
              final successColor = ctx.comfort.success;

              await CloudMessagingService().broadcastHolidayAnnouncement(
                branchId: widget.branchId,
                title: title.isNotEmpty ? title : '🏖️ Madrassa Holiday Announcement',
                message: msg,
                holidayDate: date,
              );

              if (mounted) {
                nav.pop();
                AppToast.fromSnackBar(
                  SnackBar(
                    content: const Text('🎉 Holiday Announcement broadcasted to all guardians!'),
                    backgroundColor: successColor,
                  ),
                );
              }
            },
          ),
        ],
      ),
    );
  }

  void _showTestNotificationPicker() {
    showDialog<void>(
      context: context,
      builder: (ctx) => _erpDialog(
        ctx,
        icon: Icons.notifications_active,
        tone: ctx.comfort.brand,
        title: 'Test Notification Triggers',
        maxWidth: 480,
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
        body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: _toneIcon(ctx, Icons.volunteer_activism, ctx.comfort.warning),
                title: const Text('Pending Donation Verification Alert'),
                subtitle: const Text('Simulate cashier/finance notification (routes to Donations)'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await CloudMessagingService().dispatchDonationVerificationAlert(
                    branchId: widget.branchId,
                    receiptNo: 'REC-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}',
                    donorName: 'Haji Muhammad Ali',
                    amount: 50000,
                    collectorName: 'Branch Cashier',
                  );
                },
              ),
              Divider(height: 1, color: ctx.comfort.border),
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: _toneIcon(ctx, Icons.system_update, ctx.comfort.info),
                title: const Text('App Update Notification'),
                subtitle: const Text('Simulate version release notification (opens updater)'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await CloudMessagingService().dispatchAppUpdateAlert(
                    newVersion: AutoUpdateService.currentVersion,
                    releaseNotes: 'Performance improvements, real-time sync upgrades, and enhanced notifications.',
                  );
                },
              ),
              Divider(height: 1, color: ctx.comfort.border),
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: _toneIcon(ctx, Icons.payment, ctx.comfort.success),
                title: const Text('Student Fee Payment Alert'),
                subtitle: const Text('Simulate fee receipt for guardian (routes to ledger)'),
                onTap: () async {
                  Navigator.pop(ctx);
                  await CloudMessagingService().dispatchFeePaymentAlert(
                    branchId: widget.branchId,
                    studentId: 'STD-101',
                    studentName: 'Muhammad Hamza',
                    guardianUserId: widget.userId,
                    amount: 2500,
                    remainingBalance: 0,
                  );
                },
              ),
            ],
          ),
      ),
    );
  }

  Widget _toneIcon(BuildContext ctx, IconData icon, Color tone) => Container(
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
        child: Icon(icon, size: 18, color: tone),
      );

  bool get _canBroadcast => widget.role == 'admin' || widget.role == 'supervisor' || widget.role == 'chairman';

  bool get _canAllowAccess {
    final currentRole = widget.role.toLowerCase().trim();
    return currentRole == 'hq manager' ||
        currentRole == 'admin' ||
        currentRole == 'chairman' ||
        currentRole == 'supervisor' ||
        currentRole == 'superadmin';
  }

  static bool _isRestoreRequest(Map<String, dynamic> item) =>
      (item['type'] ?? item['category'] ?? '').toString().toLowerCase().contains('access_restore') ||
      (item['title'] ?? '').toString().contains('Access Restore Request');

  void _openViewAllRequests() {
    RequestPage.focusRequest(null);
    if (widget.onViewAllRequests != null) {
      widget.onViewAllRequests!();
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => RequestPage(
            branchId: widget.branchId,
            isSupervisor: true,
          ),
        ),
      );
    }
  }

  /// Tap on a notification row: the same as tapping the old card.
  void _openNotification(_FeedRow r) {
    _markAsSeen(r.id, r.data);
    if (r.targetScreen.isNotEmpty) {
      CloudMessagingService().handleNotificationTap(r.data);
    }
  }

  _FeedRow _notificationRow(Map<String, dynamic> item, int index) {
    final id = item['_key'] ?? item['id']?.toString() ?? '$index';
    final isUrdu = item['body_ur'] != null && item['body_ur'].toString().isNotEmpty;
    final title = (isUrdu ? item['title_ur'] : item['title_en']) ?? item['title'] ?? 'Notification';
    final body = (isUrdu ? item['body_ur'] : item['body_en']) ?? item['message'] ?? '';
    final category = (item['category'] ?? item['type'] ?? 'Notification').toString().toUpperCase();
    final tsStr = item['timestamp']?.toString();
    final dt = tsStr != null ? DateTime.tryParse(tsStr) : null;
    return _FeedRow(
      key: 'n:$id',
      id: id.toString(),
      isRequest: false,
      data: item,
      title: title.toString(),
      body: body.toString(),
      isUrdu: isUrdu,
      category: category,
      when: dt?.toLocal(),
      timeText: dt != null ? DateFormat('dd MMM yyyy, hh:mm a').format(dt.toLocal()) : '',
      seen: item['seen'] == true,
      targetScreen: (item['targetScreen'] ?? item['target_screen'] ?? '').toString(),
    );
  }

  _FeedRow _requestRow(Map<String, dynamic> data) {
    final type = (data['requestType'] ?? data['type'] ?? 'request').toString().toLowerCase().trim();
    final requester = (data['requesterName'] ?? data['requestedByName'] ?? data['requestedBy'] ?? 'Staff').toString().trim();
    final raw = data['requestedAt'] ?? data['createdAt'];
    final when = raw is Timestamp ? raw.toDate() : (raw is DateTime ? raw : DateTime.tryParse(raw?.toString() ?? ''));
    return _FeedRow(
      key: 'r:${data['requestId'] ?? data['id'] ?? identityHashCode(data)}',
      id: (data['requestId'] ?? data['id'] ?? '').toString(),
      isRequest: true,
      data: data,
      title: NotificationBellHelper.getRequestTitle(data),
      body: NotificationBellHelper.getRequestSubtitle(data),
      isUrdu: false,
      category: NotificationBellHelper.getRequestTypeLabel(type),
      requestType: type,
      when: when?.toLocal(),
      timeText: NotificationBellHelper.formatRelativeOrShortTime(raw),
      seen: false,
      targetScreen: '',
      requester: requester,
      camp: RequestUtils.resolveRequestCampName(data, widget.branchId),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final hosted = widget.embedded || HomeModuleHost.isModuleRoot(context);

    final actions = <Widget>[
      if (!hosted && Navigator.of(context).canPop())
        OutlinedButton.icon(
          onPressed: () => Navigator.maybePop(context),
          icon: const Icon(GIcons.back, size: 16),
          label: const Text('Back'),
        ),
      IconButton(
        tooltip: 'Test Notification System',
        icon: Icon(Icons.notifications_active_outlined, color: c.textSecondary),
        onPressed: _showTestNotificationPicker,
      ),
      if (_canBroadcast)
        IconButton(
          tooltip: 'Broadcast Holiday Announcement',
          icon: Icon(Icons.campaign_outlined, color: c.textSecondary),
          onPressed: _showHolidayBroadcastDialog,
        ),
      OutlinedButton.icon(
        onPressed: _markAllAsSeen,
        icon: const Icon(Icons.done_all_rounded, size: 16),
        label: const Text('Mark all as read'),
      ),
      OutlinedButton.icon(
        onPressed: _clearAllNotifications,
        icon: const Icon(Icons.delete_sweep_outlined, size: 16),
        label: const Text('Clear history'),
      ),
      if (_canBroadcast)
        FilledButton.icon(
          onPressed: _showSendDialog,
          icon: const Icon(Icons.send_rounded, size: 16),
          label: const Text('Send Alert'),
        ),
    ];

    final body = FutureBuilder(
      // Opened once; a future made in build re-ran on every rebuild.
      future: _notificationsBoxReady,
      builder: (context, snapshot) {
        if (!Hive.isBoxOpen(LocalStorageService.notificationsBox)) {
          return Center(child: CircularProgressIndicator(color: c.brand));
        }

        final box = Hive.box(LocalStorageService.notificationsBox);

        return ListenableBuilder(
          listenable: NotificationBellHelper.buildCombinedListenable(),
          builder: (context, _) {
            final rawItems = <Map<String, dynamic>>[];
            for (final key in box.keys) {
              final raw = box.get(key);
              if (raw is Map) {
                final map = Map<String, dynamic>.from(raw);
                map['_key'] = key.toString();
                if (_isItemForCurrentUser(map)) {
                  rawItems.add(map);
                }
              }
            }

            // Sort latest first (each timestamp parsed once, not twice per comparison).
            final stamps = <Map<String, dynamic>, DateTime>{
              for (final m in rawItems) m: DateTime.tryParse(m['timestamp']?.toString() ?? '') ?? DateTime(1970),
            };
            rawItems.sort((a, b) => stamps[b]!.compareTo(stamps[a]!));

            // Also fetch pending requests (Medicine Stock, Token Reversal, Patient Edit, etc.)
            final pendingRequests = NotificationBellHelper.getPendingRequests(
              branchId: widget.branchId,
              role: widget.role,
            ).where((req) {
              if (_searchQuery.isNotEmpty) {
                final t = NotificationBellHelper.getRequestTitle(req).toLowerCase();
                final s = NotificationBellHelper.getRequestSubtitle(req).toLowerCase();
                if (!t.contains(_searchQuery) && !s.contains(_searchQuery)) {
                  return false;
                }
              }
              return true;
            }).toList();

            // Filter by search (the All / Unread tab is applied below, after the counts).
            final searched = rawItems.where((item) {
              if (_searchQuery.isNotEmpty) {
                final title = (item['title'] ?? item['title_en'] ?? item['title_ur'] ?? '').toString().toLowerCase();
                final message = (item['message'] ?? item['body_en'] ?? item['body_ur'] ?? '').toString().toLowerCase();
                if (!title.contains(_searchQuery) && !message.contains(_searchQuery)) {
                  return false;
                }
              }
              return true;
            }).toList();
            final unreadCount = searched.where((i) => i['seen'] != true).length;
            final items = _filterStatus == 'unread' ? searched.where((i) => i['seen'] != true).toList() : searched;

            // One feed: pending requests first (as before), then notifications.
            final all = <_FeedRow>[
              for (final req in pendingRequests) _requestRow(req),
              for (final (i, item) in items.indexed) _notificationRow(item, i),
            ];
            final categoryCounts = <String, int>{};
            for (final r in all) {
              final k = r.isRequest ? 'REQUESTS' : r.category;
              categoryCounts[k] = (categoryCounts[k] ?? 0) + 1;
            }
            final categoryOptions = {
              for (final k in categoryCounts.keys) k: k == 'REQUESTS' ? 'Pending requests' : k,
            };
            final rows = [
              for (final r in all)
                if (!_hiddenCategories.contains(r.isRequest ? 'REQUESTS' : r.category)) r,
            ];

            _FeedRow? selected;
            for (final r in rows) {
              if (r.key == _selectedKey) {
                selected = r;
                break;
              }
            }
            final wide = OfficeErp.wide(context);

            final emptyState = Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const GEmptyIllustration(
                      GEmptyIllustrationKind.notifications,
                      size: 140,
                      fallbackIcon: Icons.notifications_none_outlined,
                    ),
                    const SizedBox(height: Gsp.sp3),
                    Text(
                      _filterStatus == 'unread'
                          ? 'No unread notifications or pending requests'
                          : 'No notifications yet',
                      style: GText.body1Bold(c.textPrimary),
                    ),
                    const SizedBox(height: Gsp.sp1),
                    Text(
                      _filterStatus == 'unread'
                          ? 'You are all caught up on alerts and updates.'
                          : 'New alerts, approvals, and announcements will appear here.',
                      textAlign: TextAlign.center,
                      style: GText.body2(c.textSecondary),
                    ),
                  ],
                ),
              ),
            );

            final table = OfficeErpTable<_FeedRow>(
              rows: rows,
              rowKey: (r) => r.key,
              selectedKey: selected?.key,
              minWidth: 720,
              pageSizes: const [50, 100, 200],
              empty: emptyState,
              rowColor: (r) => (!r.isRequest && !r.seen) ? c.brand.withValues(alpha: 0.06) : null,
              onRowTap: (r) {
                if (r.isRequest) {
                  _navigateToRequest(r.data);
                  return;
                }
                if (wide) setState(() => _selectedKey = r.key);
                _openNotification(r);
                if (!wide && r.targetScreen.isEmpty) {
                  OfficeErp.showDetail(context, (sheetCtx) => _notificationPanel(r, onClose: () => Navigator.pop(sheetCtx), sheetContext: sheetCtx));
                }
              },
              columns: [
                OfficeErpColumn(
                  label: '',
                  width: 14,
                  cell: (r) => (!r.isRequest && !r.seen)
                      ? Container(width: 8, height: 8, decoration: BoxDecoration(color: c.brand, shape: BoxShape.circle))
                      : const SizedBox.shrink(),
                ),
                OfficeErpColumn(
                  label: 'Category',
                  width: 180,
                  sortValue: (r) => r.isRequest ? ' ${r.category}' : r.category,
                  cell: (r) => r.isRequest
                      ? OfficeErpChip(r.category,
                          color: RequestUtils.toneFor(r.requestType, context),
                          icon: NotificationBellHelper.getRequestIcon(r.requestType))
                      : OfficeErpChip(r.category, icon: _getNotificationIcon(r.data['type'] ?? r.data['category'])),
                ),
                OfficeErpColumn(
                  label: 'Title',
                  flex: 5,
                  sortValue: (r) => r.title.toLowerCase(),
                  cell: (r) => Directionality(
                    textDirection: r.isUrdu ? TextDirection.rtl : TextDirection.ltr,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text(r.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: (r.seen ? GText.body2(c.textPrimary) : GText.body2Bold(c.textPrimary))),
                      if (r.body.isNotEmpty)
                        Text(r.body, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                    ]),
                  ),
                ),
                OfficeErpColumn(
                  label: 'From',
                  flex: 2,
                  hideBelow: 900,
                  sortValue: (r) => (r.requester ?? '').toLowerCase(),
                  cell: (r) => OfficeErpCell.text(
                    context,
                    r.isRequest ? 'Requested by ${r.requester} · ${r.camp}' : '',
                    muted: true,
                  ),
                ),
                OfficeErpColumn(
                  label: 'Time',
                  width: 150,
                  sortValue: (r) => r.when?.millisecondsSinceEpoch ?? 0,
                  cell: (r) => OfficeErpCell.mono(context, r.timeText, color: c.textSecondary),
                ),
                OfficeErpColumn(
                  label: 'Action',
                  width: 170,
                  numeric: true,
                  cell: (r) => _rowAction(r),
                ),
              ],
            );

            final card = OfficeErpCard(
              toolbar: OfficeErpToolbar(
                search: _searchController,
                searchHint: 'Search notifications...',
                onSearch: (val) => setState(() => _searchQuery = val.trim().toLowerCase()),
                filters: [
                  OfficeErpPickFilter(
                    label: 'Category',
                    options: categoryOptions,
                    counts: categoryCounts,
                    hidden: _hiddenCategories,
                    storageKey: 'notifications_category',
                    width: 200,
                    onChanged: (h) => setState(() => _hiddenCategories = h),
                  ),
                ],
                trailing: [
                  if (pendingRequests.isNotEmpty)
                    TextButton.icon(
                      onPressed: _openViewAllRequests,
                      icon: const Icon(Icons.open_in_new_rounded, size: 15),
                      label: Text('Pending Requests & Approvals (${pendingRequests.length}) · View All'),
                    ),
                ],
              ),
              child: table,
            );

            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.only(bottom: Gsp.sp2),
                child: OfficeErpTabs(
                  labels: const ['All', 'Unread'],
                  counts: [searched.length + pendingRequests.length, unreadCount],
                  selected: _filterStatus == 'unread' ? 1 : 0,
                  onChanged: (i) => setState(() => _filterStatus = i == 1 ? 'unread' : 'all'),
                ),
              ),
              Expanded(
                child: OfficeErpMasterDetail(
                  master: card,
                  detail: (wide && selected != null && !selected.isRequest)
                      ? _notificationPanel(selected, onClose: () => setState(() => _selectedKey = null))
                      : null,
                ),
              ),
            ]);
          },
        );
      },
    );

    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpPage(
        title: widget.embedded ? 'Activity & Request Feed' : 'Notifications',
        icon: Icons.notifications_rounded,
        actions: actions,
        child: body,
      ),
    );
  }

  /// The action cell: Allow Access for an access-restore request, Open Details when
  /// the notification links somewhere, Open Request for a pending request, Delete.
  Widget _rowAction(_FeedRow r) {
    final c = context.comfort;
    if (r.isRequest) {
      return TextButton.icon(
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: c.brand),
        onPressed: () => _navigateToRequest(r.data),
        icon: const Icon(GIcons.forward, size: 16),
        label: const Text('Open Request'),
      );
    }
    final isHandled = r.data['handled'] == true;
    final isRestore = _isRestoreRequest(r.data) && _canAllowAccess;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (isRestore)
        isHandled
            ? OfficeErpChip('Access Allowed', color: c.success, icon: Icons.check_circle_rounded)
            : FilledButton.icon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(0, 30),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                icon: const Icon(Icons.lock_open_rounded, size: 14),
                label: const Text('Allow Access'),
                onPressed: () => _handleAllowAccessFromNotification(r.id, r.data),
              )
      else if (r.targetScreen.isNotEmpty)
        IconButton(
          tooltip: 'Open Details',
          visualDensity: VisualDensity.compact,
          icon: Icon(GIcons.forward, size: 18, color: c.brand),
          onPressed: () {
            _markAsSeen(r.id, r.data);
            CloudMessagingService().handleNotificationTap(r.data);
          },
        ),
      IconButton(
        tooltip: 'Delete',
        visualDensity: VisualDensity.compact,
        icon: Icon(Icons.delete_outline_rounded, size: 18, color: c.textMuted),
        onPressed: () {
          if (_selectedKey == r.key) setState(() => _selectedKey = null);
          _deleteNotification(r.id);
        },
      ),
    ]);
  }

  /// Record panel for one notification: full message and its actions.
  Widget _notificationPanel(_FeedRow r, {VoidCallback? onClose, BuildContext? sheetContext}) {
    final c = context.comfort;
    final isHandled = r.data['handled'] == true;
    final isRestore = _isRestoreRequest(r.data) && _canAllowAccess;
    return OfficeErpDetailPanel(
      title: r.title,
      subtitle: r.timeText.isEmpty ? null : r.timeText,
      onClose: onClose,
      leading: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: c.brandSoft, borderRadius: OfficeErp.radius),
        child: Icon(_getNotificationIcon(r.data['type'] ?? r.data['category']), size: 18, color: c.brand),
      ),
      chips: [
        OfficeErpChip(r.category),
        if (!r.seen) OfficeErpChip('Unread', color: c.brand),
      ],
      actions: [
        if (isRestore)
          isHandled
              ? OfficeErpChip('Access Allowed', color: c.success, icon: Icons.check_circle_rounded)
              : FilledButton.icon(
                  icon: const Icon(Icons.lock_open_rounded, size: 16),
                  label: const Text('Allow Access'),
                  onPressed: () {
                    if (sheetContext != null) Navigator.pop(sheetContext);
                    _handleAllowAccessFromNotification(r.id, r.data);
                  },
                )
        else if (r.targetScreen.isNotEmpty)
          OutlinedButton.icon(
            icon: const Icon(GIcons.forward, size: 16),
            label: const Text('Open Details'),
            onPressed: () {
              _markAsSeen(r.id, r.data);
              CloudMessagingService().handleNotificationTap(r.data);
            },
          ),
        TextButton.icon(
          style: TextButton.styleFrom(foregroundColor: c.danger),
          icon: const Icon(Icons.delete_outline_rounded, size: 16),
          label: const Text('Delete'),
          onPressed: () {
            if (sheetContext != null) Navigator.pop(sheetContext);
            setState(() => _selectedKey = null);
            _deleteNotification(r.id);
          },
        ),
      ],
      children: [
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp3),
          child: Directionality(
            textDirection: r.isUrdu ? TextDirection.rtl : TextDirection.ltr,
            child: Text(r.body, style: GText.body2(c.textPrimary).copyWith(height: 1.5)),
          ),
        ),
        OfficeErpFacts(title: 'Notification', facts: [
          ('App', kAppTitle),
          ('Category', r.category),
          ('Time', r.timeText),
          ('Status', r.seen ? 'Read' : 'Unread'),
        ]),
      ],
    );
  }

  /// Handle "Allow Access" directly from Notification Card
  Future<void> _handleAllowAccessFromNotification(String notifId, Map<String, dynamic> item) async {
    final uid = (item['userId'] ?? item['targetUserId'] ?? item['meta']?['userId'] ?? '').toString();
    final name = (item['requesterName'] ?? item['name'] ?? item['meta']?['name'] ?? 'User').toString();
    final branch = (item['branchId'] ?? item['meta']?['branchId'] ?? widget.branchId).toString();
    final email = (item['email'] ?? item['meta']?['email'] ?? '').toString();

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => _erpDialog(
        ctx,
        icon: Icons.check_circle_rounded,
        tone: ctx.comfort.success,
        title: 'Allow App Access',
        maxWidth: 440,
        onClose: () => Navigator.pop(ctx, false),
        body: Text('Confirm and restore app access for $name?', style: GText.body2(ctx.comfort.textPrimary)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.lock_open_rounded, size: 16),
            label: const Text('Allow & Restore'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    final nowIso = DateTime.now().toIso8601String();
    final updates = <String, dynamic>{
      'status': 'active',
      'accountStatus': 'active',
      'isActive': true,
      'isRevoked': false,
      'accessRevoked': false,
      'restoreRequested': false,
      'restoreRequestStatus': 'approved',
      'restoredAt': nowIso,
      'restoredBy': widget.role,
      'revocationReason': null,
      'revokedAt': null,
      'updatedAt': nowIso,
    };

    // 1. Update in local Hive
    if (Hive.isBoxOpen('local_users')) {
      final box = Hive.box('local_users');
      for (final key in [uid, email]) {
        if (key.isEmpty) continue;
        final raw = box.get(key);
        if (raw is Map) {
          final u = Map<String, dynamic>.from(raw)..addAll(updates);
          await box.put(key, u);
        }
      }
      for (final k in box.keys) {
        final val = box.get(k);
        if (val is Map && (val['uid'] == uid || val['id'] == uid)) {
          final u = Map<String, dynamic>.from(val)..addAll(updates);
          await box.put(k, u);
        }
      }
      await box.flush();
    }

    // 2. Update Firestore
    if (uid.isNotEmpty) {
      try {
        await FirebaseFirestore.instance.collection('users').doc(uid).set({
          ...updates,
          'restoredAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true)).timeout(const Duration(seconds: 4));

        if (branch.isNotEmpty && branch != 'all' && branch != 'global') {
          await FirebaseFirestore.instance.collection('branches').doc(branch).collection('users').doc(uid).set({
            ...updates,
            'restoredAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true)).timeout(const Duration(seconds: 3));
        }
      } catch (_) {}
    }

    // 3. Mark notification as handled
    try {
      if (Hive.isBoxOpen(LocalStorageService.notificationsBox)) {
        final nBox = Hive.box(LocalStorageService.notificationsBox);
        final updatedNotif = Map<String, dynamic>.from(item)
          ..['handled'] = true
          ..['seen'] = true;
        await nBox.put(notifId, LocalStorageService.sanitize(updatedNotif));
      }
    } catch (_) {}

    // 4. Send confirmation notification back to user
    try {
      final clientNotifId = 'restored_${uid}_${DateTime.now().millisecondsSinceEpoch}';
      final notif = {
        'id': clientNotifId,
        'title': '🎉 Access Restored',
        'message': 'Your app access has been approved and restored by the HQ Manager. You can now log in normally.',
        'category': 'Account Alert',
        'type': 'access_restored',
        'targetUserId': uid,
        'branchId': branch,
        'timestamp': nowIso,
        'seen': false,
      };
      if (Hive.isBoxOpen(LocalStorageService.notificationsBox)) {
        await Hive.box(LocalStorageService.notificationsBox).put(clientNotifId, notif);
      }
    } catch (_) {}

    if (mounted) {
      setState(() {});
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text('✅ Access allowed and restored for $name'),
          backgroundColor: context.comfort.success,
        ),
      );
    }
  }

  IconData _getNotificationIcon(dynamic type) {
    final t = type?.toString().toLowerCase() ?? '';
    if (t.contains('restore') || t.contains('access') || t.contains('revoke')) return Icons.lock_open_rounded;
    if (t.contains('donation')) return Icons.volunteer_activism_outlined;
    if (t.contains('update')) return Icons.system_update_alt_rounded;
    if (t.contains('fee') || t.contains('salary') || t.contains('finance')) return Icons.account_balance_wallet_outlined;
    if (t.contains('madrassa') || t.contains('student')) return Icons.menu_book_outlined;
    if (t.contains('token') || t.contains('doctor')) return Icons.medical_services_outlined;
    if (t.contains('patient') || t.contains('reception')) return Icons.person_outline;
    if (t.contains('inventory')) return Icons.inventory_2_outlined;
    return Icons.notifications_outlined;
  }
}

/// One row of the feed: a pending request or a notification.
class _FeedRow {
  _FeedRow({
    required this.key,
    required this.id,
    required this.isRequest,
    required this.data,
    required this.title,
    required this.body,
    required this.isUrdu,
    required this.category,
    required this.when,
    required this.timeText,
    required this.seen,
    required this.targetScreen,
    this.requestType = '',
    this.requester,
    this.camp,
  });
  final String key;
  final String id;
  final bool isRequest;
  final Map<String, dynamic> data;
  final String title;
  final String body;
  final bool isUrdu;
  final String category;
  final DateTime? when;
  final String timeText;
  final bool seen;
  final String targetScreen;
  final String requestType;
  final String? requester;
  final String? camp;
}

/// Dialog shell of office/offboard_dialog.dart: header (tone icon, title, close),
/// scrolling body, footer actions.
Widget _erpDialog(
  BuildContext ctx, {
  required IconData icon,
  required Color tone,
  required String title,
  String? subtitle,
  required Widget body,
  required List<Widget> actions,
  double maxWidth = 520,
  VoidCallback? onClose,
}) {
  final c = ctx.comfort;
  return Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    clipBehavior: Clip.antiAlias,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: 860),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                  child: Icon(icon, color: tone, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: GText.h3(c.textPrimary)),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(subtitle, style: GText.caption(c.textSecondary)),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: onClose ?? () => Navigator.pop(ctx),
                  icon: Icon(Icons.close_rounded, color: c.textSecondary),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: body,
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: actions,
            ),
          ),
        ],
      ),
    ),
  );
}