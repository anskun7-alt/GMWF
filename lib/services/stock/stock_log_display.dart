// lib/services/stock/stock_log_display.dart
//
// How one inventory activity-log entry (Hive `local_audit_logs`, `inv_log_*`) is shown.
// Display only: entries are never rewritten.
//
// Why this exists (2026-12-07): the Activity log showed many cards as "STOCK ADDED · — ·
// Unknown". The label rule matched any action containing "stock" or "proforma", so automatic
// stock checks, the one-time repair and "medicine hidden / shown in a branch" were all called
// "Stock added". Those entries also keep the medicine as a barcode or inside `details`, and the
// person as `performedBy` / `details.by` / `details.device`, not `medicineName` /
// `performedByName`.

class StockLogView {
  const StockLogView({
    required this.group,
    required this.label,
    required this.title,
    required this.person,
    this.type = '',
    this.dose = '',
    this.detail,
  });

  /// Filter group: added / removed / edited / counted / dispensed / requests.
  final String group;

  /// Short upper-case tag, e.g. "STOCK ADDED", "HIDDEN IN BRANCH".
  final String label;

  /// Main line: the medicine, or a summary for automatic entries.
  final String title;

  /// Who did it ("Automatic" for app checks, "Not recorded" when the entry has nobody).
  final String person;

  final String type;
  final String dose;

  /// Extra line (stock-check medicines, repair figures).
  final String? detail;
}

class StockLogDisplay {
  StockLogDisplay._();

  static bool _isCheck(String a) => a == 'stock_check';
  static bool _isRepair(String a) => a.startsWith('stock_repair');
  static bool _isAutomatic(String a) => _isCheck(a) || _isRepair(a);

  /// Which filter group an action belongs to.
  static String group(String action) {
    final a = action.toLowerCase();
    if (_isAutomatic(a)) return 'counted';
    if (a.startsWith('hide_proforma') || a.startsWith('show_proforma')) return 'edited';
    if (a.contains('request')) return 'requests';
    if (a.contains('dispens')) return 'dispensed';
    if (a.contains('remove') || a.contains('wipe') || a.contains('delete') || a.contains('unbarcoded')) {
      return 'removed';
    }
    if (a.contains('count')) return 'counted';
    if (a.contains('edit') || a.contains('expiry') || a.contains('rename') || a.contains('update_details') ||
        a.contains('merge')) {
      return 'edited';
    }
    if (a.contains('add') || a.contains('restock') || a.contains('regist') || a.contains('batch') ||
        a.contains('proforma') || a.contains('stock')) {
      return 'added';
    }
    return 'edited';
  }

  /// Short tag for the card.
  static String label(String action) {
    final a = action.toLowerCase();
    if (_isCheck(a)) return 'STOCK CHECK';
    if (_isRepair(a)) return 'STOCK REPAIR';
    if (a.startsWith('hide_proforma')) return 'HIDDEN IN BRANCH';
    if (a.startsWith('show_proforma')) return 'SHOWN IN BRANCH';
    if (a == 'add_proforma_medicine' || a.contains('regist')) return 'NEW MEDICINE';
    if (a == 'delete_proforma_medicine') return 'REMOVED FROM CATALOGUE';
    if (a.contains('merge')) return a.contains('request') ? 'MERGE REQUESTED' : 'BATCHES MERGED';
    switch (group(a)) {
      case 'added':
        return 'STOCK ADDED';
      case 'removed':
        return a.contains('wipe') ? 'INVENTORY WIPED' : 'REMOVED';
      case 'counted':
        return 'STOCK COUNTED';
      case 'dispensed':
        return 'DISPENSED';
      case 'requests':
        if (a.contains('reject')) return 'REQUEST REJECTED';
        if (a.contains('approv')) return 'REQUEST APPROVED';
        return 'EDIT REQUESTED';
      default:
        return 'EDITED';
    }
  }

  /// Plain words for the batch dialog's "What happened" list.
  static String shortLabel(String action) {
    final l = label(action);
    return l[0] + l.substring(1).toLowerCase();
  }

  static String _s(Object? v) {
    final t = (v ?? '').toString().trim();
    return (t == 'null' || t == '—') ? '' : t;
  }

  static final RegExp _idLike = RegExp(r'^[A-Za-z0-9_\-]{20,}$');

  static String _title(String raw) => raw
      .split(RegExp(r'[\s\-_]+'))
      .where((w) => w.isNotEmpty)
      .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');

  static final RegExp _dateLike = RegExp(r'^\d{1,4}(-\d{1,4}){1,2}$');

  /// Name / form / strength read back from a batch id such as
  /// "null--magnesium-trisilicate--tablet--500-mg--01-09-2028". Empty parts when unreadable.
  static ({String name, String type, String dose}) fromBatchId(String id) {
    var parts = id.trim().split('--').where((p) => p.trim().isNotEmpty).toList();
    if (parts.isNotEmpty && parts.first.toLowerCase() == 'null') parts = parts.sublist(1);
    if (parts.isNotEmpty && _dateLike.hasMatch(parts.last)) parts = parts.sublist(0, parts.length - 1);
    if (parts.isEmpty) return (name: '', type: '', dose: '');
    final name = _title(parts.first);
    final type = parts.length > 1 ? _title(parts[1]) : '';
    final dose = parts.length > 2
        ? parts.sublist(2).map((d) => d.replaceAll('-', ' ')).where((d) => d.toLowerCase() != 'standard').join(' + ')
        : '';
    return (name: name, type: type, dose: dose);
  }

  /// Everything the card needs. [catalogueName] turns a Proforma barcode ("606") into its
  /// medicine name when the entry did not store one.
  static StockLogView of(Map e, {String? Function(String barcode)? catalogueName}) {
    final action = _s(e['action']);
    final a = action.toLowerCase();
    final details = e['details'] is Map ? e['details'] as Map : const {};

    // Who.
    String person = '';
    for (final v in [e['performedByName'], e['createdByName'], e['requesterName'], e['performedBy'], details['by']]) {
      final s = _s(v);
      if (s.isNotEmpty && !_idLike.hasMatch(s)) {
        person = s;
        break;
      }
    }
    if (person.isEmpty && _s(details['device']).isNotEmpty) person = 'Desk: ${_s(details['device'])}';
    if (person.isEmpty) person = _isAutomatic(a) ? 'Automatic (app)' : 'Not recorded';

    // Automatic entries: a summary instead of a medicine.
    if (_isCheck(a)) {
      final rows = details['rows'] is List ? (details['rows'] as List).whereType<Map>().toList() : const <Map>[];
      final names = rows
          .map((r) => _s(r['name']).isNotEmpty ? _s(r['name']) : fromBatchId(_s(r['medicineId'])).name)
          .where((n) => n.isNotEmpty)
          .toList();
      final shown = names.take(3).join(', ');
      final more = names.length > 3 ? ' +${names.length - 3} more' : '';
      return StockLogView(
        group: group(a),
        label: label(a),
        title: rows.isEmpty
            ? 'Stock check: no differences'
            : 'Stock check: ${rows.length} medicine${rows.length == 1 ? '' : 's'} corrected',
        person: person,
        detail: [if (shown.isNotEmpty) '$shown$more', if (_s(details['action']).isNotEmpty) _s(details['action'])]
            .join(' · '),
      );
    }
    if (_isRepair(a)) {
      String n(String k) => _s(details[k]).replaceFirst(RegExp(r'\.0$'), '');
      final bits = [
        if (n('recordsKept').isNotEmpty) '${n('recordsKept')} kept',
        if (n('duplicatesMerged').isNotEmpty) '${n('duplicatesMerged')} merged',
        if (n('junkRemoved').isNotEmpty) '${n('junkRemoved')} junk removed',
        if (n('quarantined').isNotEmpty) '${n('quarantined')} set aside',
        if (n('documents').isNotEmpty) '${n('documents')} cloud records checked',
      ];
      return StockLogView(
        group: group(a),
        label: label(a),
        title: a.endsWith('_cloud') ? 'One-time stock repair (cloud)' : 'One-time stock repair',
        person: person,
        detail: bits.isEmpty ? null : bits.join(' · '),
      );
    }

    // Medicine.
    var name = _s(e['medicineName']).isNotEmpty ? _s(e['medicineName']) : _s(e['name']);
    var type = _s(e['medicineType']).isNotEmpty ? _s(e['medicineType']) : _s(e['type']);
    var dose = _s(e['dose']);
    if (name.isEmpty) {
      final code = [e['medicineCode'], e['barcode'], details['barcode']].map(_s).firstWhere(
            (s) => s.isNotEmpty,
            orElse: () => '',
          );
      if (code.isNotEmpty) {
        name = catalogueName?.call(code) ?? '';
        if (name.isEmpty) name = 'Barcode $code';
      }
    }
    if (name.isEmpty) {
      final id = _s(e['medicineId']).isNotEmpty ? _s(e['medicineId']) : _s(e['docId']);
      final b = fromBatchId(id);
      name = b.name;
      if (type.isEmpty) type = b.type;
      if (dose.isEmpty) dose = b.dose;
    }
    if (name.isEmpty) name = 'Medicine not named';
    return StockLogView(
      group: group(a),
      label: label(a),
      title: name,
      person: person,
      type: type,
      dose: dose,
      detail: _s(details['reason']).isNotEmpty && _s(e['reason']).isEmpty ? 'Reason: ${_s(details['reason'])}' : null,
    );
  }
}
