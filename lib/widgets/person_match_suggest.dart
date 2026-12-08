// lib/widgets/person_match_suggest.dart
//
// Users (logins) and HR employees are separate records (user, 2026-12-03): nothing
// links or copies between them automatically. While a form is being filled, this
// strip SUGGESTS records from the other side that look like the same person
// (CNIC, phone, name). Only when the person picks one are the available details
// copied into the form, and only then may the form link the two.

import 'package:gmwf/utils/quiet_log.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:hive/hive.dart';

import '../services/local_storage_service.dart';

enum PersonSide { user, employee }

class PersonMatch {
  PersonMatch(this.id, this.data, this.score, this.why);
  final String id;
  final Map<String, dynamic> data;
  final int score;
  final String why;

  String get name => (data['name'] ?? data['displayName'] ?? data['username'] ?? data['employeeName'] ?? '').toString().trim();
  String get role => (data['designation'] ?? data['role'] ?? '').toString().trim();
  String get branch => (data['branchId'] ?? '').toString().trim();
  String get username => (data['username'] ?? '').toString().trim();
  String get cnic => (data['cnic'] ?? data['identification'] ?? '').toString().trim();
  String get phone => (data['phone'] ?? data['phoneNumber'] ?? '').toString().trim();
  String get department => (data['department'] ?? '').toString().trim();
  String get gender => (data['gender'] ?? '').toString().trim();
  String get photo =>
      (data['profilePictureUrl'] ?? data['profilePicture'] ?? data['photoUrl'] ?? data['profileImage'] ?? '').toString().trim();
}

class PersonMatchFinder {
  PersonMatchFinder._();

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');
  static String _name(Object? v) => (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

  static bool _isDeleted(Map m) => m['isDeleted'] == true || m['deleted'] == true || (m['deletedAt'] ?? '').toString().isNotEmpty;

  /// Records of [side] that look like the person being typed. Best first, max [limit].
  static List<PersonMatch> find(PersonSide side, {String name = '', String cnic = '', String phone = '', int limit = 3}) {
    final n = _name(name);
    final c = _digits(cnic);
    final p = _digits(phone);
    if (n.length < 3 && c.length < 5 && p.length < 7) return const [];

    final rows = <String, Map<String, dynamic>>{};
    try {
      if (side == PersonSide.user) {
        for (final u in LocalStorageService.getAllLocalUsers()) {
          final id = (u['uid'] ?? u['id'] ?? u['username'] ?? '').toString();
          final role = (u['role'] ?? '').toString().toLowerCase();
          if (id.isEmpty || _isDeleted(u) || role.contains('guardian') || role.contains('student') || role.contains('patient')) continue;
          rows.putIfAbsent(id, () => u);
        }
      } else if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final box = Hive.box(LocalStorageService.employeesBox);
        for (final k in box.keys) {
          final v = box.get(k);
          if (v is! Map) continue;
          final m = Map<String, dynamic>.from(v);
          final id = (m['localId'] ?? m['id'] ?? k).toString();
          if (_isDeleted(m)) continue;
          rows.putIfAbsent(id, () => m);
        }
      }
    } catch (e, st) { logQuiet(e, st, 'person_match_suggest#1'); }

    final out = <PersonMatch>[];
    rows.forEach((id, m) {
      var score = 0;
      final why = <String>[];
      final mc = _digits(m['cnic'] ?? m['identification']);
      final mp = _digits(m['phone'] ?? m['phoneNumber']);
      final mn = _name(m['name'] ?? m['displayName'] ?? m['employeeName'] ?? m['username']);
      if (c.length == 13 && mc == c) {
        score += 100;
        why.add('same CNIC');
      } else if (c.length >= 5 && mc.startsWith(c)) {
        score += 30;
        why.add('CNIC starts the same');
      }
      if (p.length >= 10 && mp.length >= 10 && mp.substring(mp.length - 10) == p.substring(p.length - 10)) {
        score += 60;
        why.add('same phone');
      }
      if (n.length >= 3 && mn.isNotEmpty) {
        if (mn == n) {
          score += 50;
          why.add('same name');
        } else if (mn.startsWith(n) || mn.contains(n)) {
          score += 20;
          why.add('similar name');
        }
      }
      if (score >= 20) out.add(PersonMatch(id, m, score, why.join(', ')));
    });
    out.sort((a, b) => b.score.compareTo(a.score));
    return out.take(limit).toList();
  }
}

/// "Is this the same person as …?" strip. Rebuilds as the [watch] fields change;
/// hidden once something was picked or dismissed.
class PersonMatchSuggest extends StatefulWidget {
  const PersonMatchSuggest({
    super.key,
    required this.side,
    required this.name,
    required this.cnic,
    this.phone,
    required this.onPick,
    this.excludeIds = const {},
  });

  final PersonSide side;
  final TextEditingController name;
  final TextEditingController cnic;
  final TextEditingController? phone;
  final ValueChanged<PersonMatch> onPick;
  final Set<String> excludeIds;

  @override
  State<PersonMatchSuggest> createState() => _PersonMatchSuggestState();
}

class _PersonMatchSuggestState extends State<PersonMatchSuggest> {
  final Set<String> _dismissed = {};

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.name, widget.cnic, ?widget.phone]),
      builder: (context, _) {
        final matches = PersonMatchFinder.find(
          widget.side,
          name: widget.name.text,
          cnic: widget.cnic.text,
          phone: widget.phone?.text ?? '',
        ).where((m) => !_dismissed.contains(m.id) && !widget.excludeIds.contains(m.id)).toList();
        if (matches.isEmpty) return const SizedBox.shrink();
        final other = widget.side == PersonSide.user ? 'user account' : 'employee record';
        return Container(
          margin: const EdgeInsets.only(bottom: Gsp.sp3),
          padding: const EdgeInsets.all(Gsp.sp3),
          decoration: BoxDecoration(
            color: c.info.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(Gr.r3),
            border: Border.all(color: c.info.withValues(alpha: 0.3)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(GIcons.info, size: 16, color: c.info),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Text('Is this the same person as an existing $other? Pick one to fill in its details — nothing is linked unless you choose.',
                    style: GText.caption(c.textSecondary)),
              ),
            ]),
            const SizedBox(height: Gsp.sp2),
            for (final m in matches)
              Padding(
                padding: const EdgeInsets.only(top: Gsp.sp1),
                child: Material(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(Gr.r2),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                    child: Row(children: [
                      CircleAvatar(
                        radius: 14,
                        backgroundColor: c.brandSoft,
                        child: Text(m.name.isEmpty ? '?' : m.name[0].toUpperCase(), style: GText.label(c.brand)),
                      ),
                      const SizedBox(width: Gsp.sp2),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(m.name.isEmpty ? '(no name)' : m.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
                          Text(
                            [
                              if (m.username.isNotEmpty && widget.side == PersonSide.user) '@${m.username}',
                              if (m.role.isNotEmpty) m.role,
                              if (m.branch.isNotEmpty) m.branch,
                              m.why,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GText.caption(c.textMuted),
                          ),
                        ]),
                      ),
                      TextButton(onPressed: () => setState(() => _dismissed.add(m.id)), child: const Text('Not this')),
                      FilledButton.tonal(
                        onPressed: () {
                          setState(() => _dismissed.addAll(matches.map((x) => x.id)));
                          widget.onPick(m);
                        },
                        child: const Text('Use details'),
                      ),
                    ]),
                  ),
                ),
              ),
          ]),
        );
      },
    );
  }
}
