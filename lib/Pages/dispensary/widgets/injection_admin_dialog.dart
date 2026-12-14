// lib/pages/dispensary/widgets/injection_admin_dialog.dart
//
// "How to give" for one injection or drip line (plan Part B, §7: one tap per choice, quick
// buttons, nothing typed but numbers). Returns the new `admin` map (empty = cleared), or
// null when closed without saving. Rules and labels: services/vitals/injection_admin.dart.
// Layout (user, 2026-12-14: "looks really bad and confusing … on bigger screen we can have
// side by side"): wide screens = choices on the left, the body picture and what the
// dispenser will read on the right; small screens = one column.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'package:gmwf/services/vitals/injection_admin.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'injection_body_map.dart';

Future<Map<String, dynamic>?> showInjectionAdminDialog(
  BuildContext context, {
  required Map line,
  List<Map> otherLines = const [],
  int? ageYears,
}) {
  // Pushed as a dialog route (the window itself is a GmwfDialog).
  return Navigator.of(context).push(DialogRoute<Map<String, dynamic>>(
    context: context,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    builder: (_) => _InjectionAdminDialog(line: line, otherLines: otherLines, ageYears: ageYears),
  ));
}

class _InjectionAdminDialog extends StatefulWidget {
  const _InjectionAdminDialog({required this.line, required this.otherLines, this.ageYears});
  final Map line;
  final List<Map> otherLines;
  final int? ageYears;

  @override
  State<_InjectionAdminDialog> createState() => _InjectionAdminDialogState();
}

class _InjectionAdminDialogState extends State<_InjectionAdminDialog> {
  late final Map<String, dynamic> _a = InjectionAdmin.of(widget.line);
  late final AdminKind _kind = InjectionAdmin.kindOf(widget.line);
  late final TextEditingController _rate = TextEditingController(text: (_a['rate'] ?? '').toString());

  @override
  void dispose() {
    final c = _rate;
    Future.delayed(const Duration(milliseconds: 800), c.dispose);
    super.dispose();
  }

  void _set(String key, String? value) => setState(() {
        if (value == null || value.isEmpty || _a[key] == value) {
          _a.remove(key);
        } else {
          _a[key] = value;
        }
        if (key == 'route') {
          final allowed = InjectionAdmin.sitesFor(_a['route']?.toString()).map((s) => s.value).toSet();
          if (!allowed.contains(_a['site'])) {
            _a.remove('site');
            _a.remove('side');
          }
          if (_a['route'] != 'drip') _a.remove('intoDrip');
        }
        if (key == 'site' && _a['site'] == 'abdomen') _a.remove('side');
        if (key == 'intoDrip' && _a['intoDrip'] != null) _a['route'] = 'drip';
        if (key == 'diluent' && _a['diluent'] == null) _a.remove('diluentMl');
      });

  // ── Small building blocks ────────────────────────────────────────────────

  Widget _label(String title, {String? hint}) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(children: [
        Text(title, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.3)),
        if (hint != null) ...[
          const SizedBox(width: 6),
          Flexible(child: Text(hint, style: GText.caption(c.textMuted), overflow: TextOverflow.ellipsis)),
        ],
      ]),
    );
  }

  Widget _section(String title, List<Widget> children, {String? hint}) => Padding(
        padding: const EdgeInsets.only(bottom: Gsp.sp3),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _label(title, hint: hint),
          ...children,
        ]),
      );

  /// A choice pill: bold short word, a small plain word under it.
  Widget _pill(String key, String value, String short, {String? sub, VoidCallback? onTap, bool? on}) {
    final c = context.comfort;
    final selected = on ?? _a[key]?.toString() == value;
    return InkWell(
      onTap: onTap ?? () => _set(key, value),
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        constraints: const BoxConstraints(minWidth: 56),
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: sub == null ? 8 : 6),
        decoration: BoxDecoration(
          color: selected ? c.brand : c.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: selected ? c.brand : c.border),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(short,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: selected ? c.surface : c.textPrimary)),
          if (sub != null)
            Text(sub,
                style: TextStyle(
                    fontSize: 10, fontWeight: FontWeight.w600, color: selected ? c.surface.withValues(alpha: 0.85) : c.textMuted)),
        ]),
      ),
    );
  }

  Widget _pills(List<Widget> children) => Wrap(spacing: 6, runSpacing: 6, children: children);

  /// "Give it": on its own / in one syringe with another injection, as two clear cards.
  Widget _giveItCard({required bool selected, required IconData icon, required String title, String? sub, required VoidCallback onTap, String? blocked}) {
    final c = context.comfort;
    if (blocked != null) {
      // Not allowed (would loop or chain): shown greyed, with why.
      return Opacity(
        opacity: 0.55,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: c.surfaceSunken,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.border),
          ),
          child: Row(children: [
            Icon(Icons.block_rounded, size: 18, color: c.textMuted),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: GText.body2Bold(c.textSecondary), maxLines: 2, overflow: TextOverflow.ellipsis),
                Text(blocked, style: GText.caption(c.textSecondary)),
              ]),
            ),
          ]),
        ),
      );
    }
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? c.brand.withValues(alpha: 0.08) : c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? c.brand : c.border, width: selected ? 1.6 : 1),
        ),
        child: Row(children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: (selected ? c.brand : c.textMuted).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 17, color: selected ? c.brand : c.textSecondary),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: GText.body2Bold(c.textPrimary), maxLines: 2, overflow: TextOverflow.ellipsis),
              if (sub != null) Text(sub, style: GText.caption(c.textSecondary)),
            ]),
          ),
          Icon(selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
              size: 20, color: selected ? c.brand : c.textMuted),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final route = _a['route']?.toString();
    final drips = widget.otherLines.where((m) => InjectionAdmin.kindOf(m) == AdminKind.drip).toList();
    final injections = widget.otherLines.where((m) => InjectionAdmin.kindOf(m) == AdminKind.injection).toList();
    final warnings = InjectionAdmin.warnings(widget.line, _a, ageYears: widget.ageYears);
    final draft = {...widget.line, InjectionAdmin.field: _a};
    final summary = InjectionAdmin.lineIn(draft, [draft, ...widget.otherLines]);
    final mixPartner = InjectionAdmin.partnerOf({InjectionAdmin.field: _a}, injections);
    final partnerAdmin = mixPartner == null ? const <String, dynamic>{} : InjectionAdmin.of(mixPartner);
    final partnerRoute = mixPartner == null ? '' : InjectionAdmin.routeText(partnerAdmin, plainWords: true);
    final showBody = _kind == AdminKind.injection &&
        (mixPartner != null
            ? InjectionAdmin.sitesFor(partnerAdmin['route']?.toString()).isNotEmpty || partnerAdmin['site'] != null
            : route != 'drip' && route != 'iv' && route != 'iv_slow');

    // ── Choices ──
    final choices = <Widget>[
      if (_kind == AdminKind.injection) ...[
        // One syringe for two injections (user, 2026-12-12): picked first; then this one
        // follows the other injection's route and site, and the pair takes one syringe.
        if (injections.isNotEmpty)
          _section('GIVE IT', [
            _giveItCard(
              selected: mixPartner == null,
              icon: Icons.vaccines_rounded,
              title: 'On its own',
              sub: 'Its own syringe and needle',
              onTap: () => _set('mixWith', null),
            ),
            for (final m in injections) ...[
              const SizedBox(height: 6),
              _giveItCard(
                selected: _a['mixWith']?.toString() == InjectionAdmin.labelOf(m),
                blocked: InjectionAdmin.cannotMix(widget.line, m, [widget.line, ...widget.otherLines]),
                icon: Icons.link_rounded,
                title: 'In one syringe with ${InjectionAdmin.labelOf(m)}',
                sub: 'Drawn into the same syringe; one needle for both',
                onTap: () => setState(() {
                  _a['mixWith'] = InjectionAdmin.labelOf(m);
                  for (final k in const ['route', 'site', 'side', 'intoDrip']) {
                    _a.remove(k);
                  }
                }),
              ),
            ],
          ]),
        if (mixPartner != null)
          Container(
            margin: const EdgeInsets.only(bottom: Gsp.sp3),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: c.infoBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.info.withValues(alpha: 0.3)),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.info_outline_rounded, size: 18, color: c.info),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  partnerRoute.isEmpty
                      ? 'Route and place come from ${InjectionAdmin.labelOf(mixPartner)}: set them on that injection.'
                      : 'Given as $partnerRoute, the way set on ${InjectionAdmin.labelOf(mixPartner)}.',
                  style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ]),
          )
        else ...[
          _section('ROUTE', [
            _pills([for (final r in InjectionAdmin.routes) _pill('route', r.value, r.short, sub: _routeSub(r.value))]),
          ]),
          if (route == 'drip')
            _section('INTO WHICH DRIP', [
              if (drips.isEmpty)
                Text('Add the drip (e.g. Normal Saline 100 ml) to this prescription first.', style: GText.caption(c.textMuted))
              else
                _pills([for (final d in drips) _pill('intoDrip', InjectionAdmin.labelOf(d), InjectionAdmin.labelOf(d))]),
            ]),
          if (InjectionAdmin.sitesFor(route).isNotEmpty)
            _section('PLACE', hint: 'or tap the body', [
              _pills([
                for (final s in InjectionAdmin.sitesFor(route)) _pill('site', s.value, s.short),
                if (_a['site'] != null && _a['site'] != 'abdomen') ...[
                  Container(width: 1, height: 30, color: c.border, margin: const EdgeInsets.symmetric(horizontal: 4)),
                  for (final s in InjectionAdmin.sides) _pill('side', s.value, s.plain),
                ],
              ]),
            ]),
        ],
        _section('DILUTE WITH', hint: 'optional', [
          _pills([for (final d in InjectionAdmin.diluents) _pill('diluent', d.value, d.short, sub: _diluentSub(d.value))]),
          if (_a['diluent'] != null) ...[
            const SizedBox(height: 8),
            _pills([for (final ml in InjectionAdmin.diluentMls) _pill('diluentMl', ml, '$ml ml')]),
          ],
        ]),
      ] else ...[
        _section('HOW FAST', [
          _pills([for (final u in InjectionAdmin.rateUnits) _pill('rateUnit', u.value, u.short)]),
        ]),
        if (_a['rateUnit'] != null && _a['rateUnit'] != 'fast')
          Padding(
            padding: const EdgeInsets.only(bottom: Gsp.sp3),
            child: SizedBox(
              width: 200,
              child: TextField(
                controller: _rate,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
                decoration: InputDecoration(
                  isDense: true,
                  labelText: _a['rateUnit'] == 'dpm' ? 'Drops a minute' : 'Over how many ${_a['rateUnit'] == 'h' ? 'hours' : 'minutes'}',
                  border: const OutlineInputBorder(),
                ),
                onChanged: (v) => setState(() => v.trim().isEmpty ? _a.remove('rate') : _a['rate'] = v.trim()),
              ),
            ),
          ),
        Text('Injections given into this drip are set on the injection itself ("In drip").',
            style: GText.caption(c.textMuted)),
      ],
    ];

    // ── Picture + what the dispenser reads ──
    final bodyCard = showBody
        ? Container(
            padding: const EdgeInsets.all(Gsp.sp3),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: c.border),
            ),
            child: InjectionBodyMap(
              route: mixPartner != null ? partnerAdmin['route']?.toString() : route,
              site: (mixPartner != null ? partnerAdmin['site'] : _a['site'])?.toString(),
              side: (mixPartner != null ? partnerAdmin['side'] : _a['side'])?.toString(),
              onPick: mixPartner != null
                  ? null
                  : (site, side, newRoute) => setState(() {
                        if (newRoute != null) {
                          _a['route'] = newRoute;
                          _a.remove('intoDrip');
                        }
                        _a['site'] = site;
                        if (side == null) {
                          _a.remove('side');
                        } else {
                          _a['side'] = side;
                        }
                      }),
            ),
          )
        : null;

    final readout = Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: summary.isEmpty ? c.surfaceSunken : c.brand.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: summary.isEmpty ? c.border : c.brand.withValues(alpha: 0.3)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(GIcons.dispensary, size: 18, color: summary.isEmpty ? c.textMuted : c.brand),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('THE DISPENSER READS', style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(
              summary.isEmpty ? 'Nothing set yet: only the medicine.' : summary,
              style: GText.body2(summary.isEmpty ? c.textMuted : c.textPrimary).copyWith(fontWeight: FontWeight.w600),
            ),
          ]),
        ),
      ]),
    );

    final warningBox = [
      for (final w in warnings)
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp2),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(GIcons.warning, size: 16, color: c.warning),
            const SizedBox(width: Gsp.sp2),
            Expanded(child: Text(w, style: GText.caption(c.warning))),
          ]),
        ),
    ];

    final Widget body = wide
        ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              flex: 5,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: choices),
            ),
            const SizedBox(width: Gsp.sp4),
            Expanded(
              flex: 5,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                if (bodyCard != null) ...[bodyCard, const SizedBox(height: Gsp.sp3)],
                readout,
                ...warningBox,
              ]),
            ),
          ])
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            ...choices,
            if (bodyCard != null) ...[bodyCard, const SizedBox(height: Gsp.sp3)],
            readout,
            ...warningBox,
          ]);

    return GmwfDialog(
      icon: GIcons.medicine,
      title: 'How to give',
      subtitle: InjectionAdmin.labelOf(widget.line),
      maxWidth: wide && _kind == AdminKind.injection ? 900 : 520,
      body: body,
      actions: [
        if (_a.isNotEmpty)
          TextButton(onPressed: () => Navigator.of(context).pop(<String, dynamic>{}), child: const Text('Clear')),
        GmwfPrimaryButton(
          label: 'Save',
          icon: GIcons.check,
          onPressed: () => Navigator.of(context).pop(Map<String, dynamic>.from(_a)),
        ),
      ],
    );
  }

  static String _routeSub(String v) => switch (v) {
        'im' => 'muscle',
        'iv' => 'vein',
        'iv_slow' => 'vein, slow',
        'sc' => 'under skin',
        'id' => 'into skin',
        'drip' => 'into drip',
        _ => '',
      };

  static String _diluentSub(String v) => switch (v) {
        'wfi' => 'water',
        'ns' => 'saline 0.9%',
        'ligno' => 'lignocaine',
        _ => '',
      };
}
