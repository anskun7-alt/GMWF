// Branch patient records: the picture of the chosen day(s) and the full day report
// (user, 2026-12-11: "a button to download the full day report … the meds used for how many and
// which patient including their CNIC, and token / serial number"). Built from the records the
// screen shows; nothing is read from anywhere else.

import 'package:intl/intl.dart';

import 'stock/ledger_export.dart';

/// One medicine line of one token.
class DayReportMed {
  final String name;
  final double qty;
  final String timing;
  /// "TAB-001" (catalogue barcode with its form code), or empty.
  final String barcode;
  const DayReportMed(this.name, this.qty, this.timing, [this.barcode = '']);
}

/// One token, as the report needs it.
class DayReportVisit {
  final String date, token, name, cnic, ageGender, type, status, doctor, facility;
  final bool isChild, isVitals;
  final List<DayReportMed> meds;
  const DayReportVisit({
    required this.date,
    required this.token,
    required this.name,
    required this.cnic,
    required this.ageGender,
    required this.type,
    required this.status,
    required this.doctor,
    required this.facility,
    required this.isChild,
    required this.isVitals,
    required this.meds,
  });

  double get units => meds.fold(0.0, (s, m) => s + m.qty);
}

class DayReportMedTotal {
  final String name;
  String barcode = '';
  double units = 0;
  final Set<String> tokens = {};
  DayReportMedTotal(this.name);
  int get patients => tokens.length;
}

class BranchDayReport {
  BranchDayReport._();

  static double _num(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}'.trim()) ?? 0;

  /// The medicines of a token record (prescription map, then the token's own list).
  static List<DayReportMed> medsOf(Map p, {String Function(Map med)? barcodeOf}) {
    final pres = p['prescription'];
    final list = (pres is Map ? pres['medicines'] : null) ?? p['medicines'] ?? p['prescriptions'];
    final out = <DayReportMed>[];
    if (list is! List) return out;
    for (final m in list) {
      if (m is! Map) continue;
      final name = '${m['name'] ?? m['medicineName'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      final dose = '${m['dosage'] ?? m['dose'] ?? ''}'.trim();
      final q = _num(m['quantity'] ?? m['qty'] ?? m['units']);
      out.add(DayReportMed(dose.isEmpty ? name : '$name ($dose)', q <= 0 ? 1 : q, '${m['timing'] ?? ''}'.trim(),
          barcodeOf == null ? '' : barcodeOf(m)));
    }
    return out;
  }

  /// Medicine totals, most given first.
  static List<DayReportMedTotal> medicineTotals(List<DayReportVisit> visits, {bool dispensedOnly = true}) {
    final by = <String, DayReportMedTotal>{};
    for (final v in visits) {
      if (dispensedOnly && v.status != 'Dispensed') continue;
      for (final m in v.meds) {
        final t = by.putIfAbsent(m.name.toLowerCase(), () => DayReportMedTotal(m.name));
        t.units += m.qty;
        if (t.barcode.isEmpty) t.barcode = m.barcode;
        t.tokens.add(v.token);
      }
    }
    final list = by.values.toList()..sort((a, b) => b.units.compareTo(a.units));
    return list;
  }

  static String _q(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  static LedgerReport report({
    required List<DayReportVisit> visits,
    required String place,
    required DateTime from,
    required DateTime to,
  }) {
    final df = DateFormat('dd-MM-yyyy');
    final period = DateUtils0.sameDay(from, to) ? df.format(from) : '${df.format(from)} to ${df.format(to)}';
    final sorted = [...visits]..sort((a, b) => '${a.date}|${a.token}'.compareTo('${b.date}|${b.token}'));
    final dispensed = sorted.where((v) => v.status == 'Dispensed').toList();
    final totals = medicineTotals(sorted);
    final units = totals.fold(0.0, (s, t) => s + t.units);
    final children = sorted.where((v) => v.isChild).length;
    return LedgerReport(
      title: 'Day report: patients and medicines',
      place: place,
      period: period,
      notes: [
        '${sorted.length} tokens · ${dispensed.length} dispensed · ${sorted.length - children} adults, $children children · '
            '${_q(units)} units of medicine given.',
        'Medicines count only tokens that were dispensed. A child shows the guardian\'s CNIC.',
        'Quantities are what the doctor prescribed on the token.',
      ],
      fileBase: 'GMWF_Day_report_${place.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')}_${DateFormat('yyyyMMdd').format(from)}',
      tables: [
        LedgerTable(
          title: 'Medicines given',
          headers: const ['Barcode', 'Medicine', 'Units given', 'Patients'],
          widths: const [1.2, 4, 1.2, 1.2],
          rows: [for (final t in totals) [t.barcode, t.name, t.units, t.patients]],
          totals: ['', 'Total', units, dispensed.length],
        ),
        LedgerTable(
          title: 'Each patient',
          headers: const ['Date', 'Token', 'Patient', 'Adult / child', 'CNIC', 'Age / gender', 'Type', 'Status', 'Doctor', 'Medicines (units)', 'Units'],
          widths: const [1.3, 1.8, 2, 1, 1.9, 1.3, 1.1, 1.2, 1.6, 4.5, 0.8],
          rows: [
            for (final v in sorted)
              [
                v.date,
                v.token,
                v.name,
                v.isChild ? 'Child' : 'Adult',
                v.cnic.isEmpty ? '' : (v.isChild ? '${v.cnic} (guardian)' : v.cnic),
                v.ageGender,
                v.type,
                v.isVitals ? 'Vitals only' : v.status,
                v.doctor,
                v.meds.map((m) => '${m.barcode.isEmpty ? '' : '${m.barcode} '}${m.name} x${_q(m.qty)}').join('; '),
                v.units,
              ],
          ],
        ),
        LedgerTable(
          title: 'Each medicine, each patient',
          headers: const ['Barcode', 'Medicine', 'Date', 'Token', 'Patient', 'CNIC', 'Units', 'Timing'],
          widths: const [1.1, 3, 1.3, 1.8, 2, 1.9, 0.8, 1],
          rows: [
            for (final t in totals)
              for (final v in dispensed)
                for (final m in v.meds)
                  if (m.name.toLowerCase() == t.name.toLowerCase()) [t.barcode, t.name, v.date, v.token, v.name, v.cnic, m.qty, m.timing],
          ],
        ),
      ],
    );
  }
}

class DateUtils0 {
  static bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
}
