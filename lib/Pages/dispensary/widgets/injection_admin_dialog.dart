// lib/pages/dispensary/widgets/injection_admin_dialog.dart
//
// "How to give" for one injection or drip line (plan Part B, §7: one tap per choice, quick
// buttons, nothing typed but numbers). Returns the new `admin` map (empty = cleared), or
// null when closed without saving. Rules and labels: services/vitals/injection_admin.dart.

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
        if (key == 'intoDrip' && _a['intoDrip'] != null) _a['route'] = 'drip';
        if (key == 'diluent' && _a['diluent'] == null) _a.remove('diluentMl');
      });

  Widget _group(String title, List<Widget> chips) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.only(bottom: Gsp.sp3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: GText.caption(c.textSecondary)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: chips),
      ]),
    );
  }

  Widget _chip(String key, String value, String label, {String? tip}) {
    final on = _a[key]?.toString() == value;
    final chip = ChoiceChip(
      label: Text(label),
      selected: on,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => _set(key, value),
    );
    return tip == null ? chip : Tooltip(message: tip, child: chip);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final route = _a['route']?.toString();
    final drips = widget.otherLines.where((m) => InjectionAdmin.kindOf(m) == AdminKind.drip).toList();
    final injections = widget.otherLines.where((m) => InjectionAdmin.kindOf(m) == AdminKind.injection).toList();
    final warnings = InjectionAdmin.warnings(widget.line, _a, ageYears: widget.ageYears);
    final draft = {...widget.line, InjectionAdmin.field: _a};
    final summary = InjectionAdmin.lineIn(draft, [draft, ...widget.otherLines]);
    final mixPartner = InjectionAdmin.partnerOf({InjectionAdmin.field: _a}, injections);
    final partnerRoute = mixPartner == null ? '' : InjectionAdmin.routeText(InjectionAdmin.of(mixPartner), plainWords: true);

    final body = <Widget>[
      if (_kind == AdminKind.injection) ...[
        // One syringe for two injections (user, 2026-12-12): picked first; then this one
        // follows the other injection's route and site, and the pair takes one syringe.
        if (injections.isNotEmpty)
          _group('Give it', [
            ChoiceChip(
              label: const Text('On its own'),
              selected: mixPartner == null,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => _set('mixWith', null),
            ),
            for (final m in injections)
              ChoiceChip(
                label: Text('In one syringe with ${InjectionAdmin.labelOf(m)}'),
                selected: _a['mixWith']?.toString() == InjectionAdmin.labelOf(m),
                visualDensity: VisualDensity.compact,
                onSelected: (_) => setState(() {
                  _a['mixWith'] = InjectionAdmin.labelOf(m);
                  for (final k in const ['route', 'site', 'side', 'intoDrip']) {
                    _a.remove(k);
                  }
                }),
              ),
          ]),
        if (mixPartner != null)
          Container(
            margin: const EdgeInsets.only(bottom: Gsp.sp3),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: c.infoBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.info.withValues(alpha: 0.3)),
            ),
            child: Text(
              'Drawn into the same syringe as ${InjectionAdmin.labelOf(mixPartner)} and given '
              '${partnerRoute.isEmpty ? 'the way set on that injection' : 'as $partnerRoute'}. '
              'One syringe and one needle for both. Set the route and site on ${InjectionAdmin.labelOf(mixPartner)}.',
              style: GText.caption(c.textPrimary),
            ),
          )
        else ...[
        _group('Route', [for (final r in InjectionAdmin.routes) _chip('route', r.value, r.short, tip: r.plain)]),
        // Tap on the figure: sets site + side (and the usual route when none is set).
        if (_kind == AdminKind.injection && route != 'drip' && route != 'iv' && route != 'iv_slow')
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Center(
              child: InjectionBodyMap(
                route: route,
                site: _a['site']?.toString(),
                side: _a['side']?.toString(),
                onPick: (site, side, newRoute) => setState(() {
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
            ),
          ),
        if (route == 'drip')
          _group('Into which drip', [
            for (final d in drips) _chip('intoDrip', InjectionAdmin.labelOf(d), InjectionAdmin.labelOf(d)),
            if (drips.isEmpty) Text('Add the drip (e.g. Normal Saline 100 ml) to this prescription first.', style: GText.caption(c.textMuted)),
          ]),
        if (InjectionAdmin.sitesFor(route).isNotEmpty) ...[
          _group('Site', [for (final s in InjectionAdmin.sitesFor(route)) _chip('site', s.value, s.short, tip: s.plain)]),
          if (_a['site'] != null)
            _group('Side', [for (final s in InjectionAdmin.sides) _chip('side', s.value, s.plain)]),
        ],
        ],
        _group('Dilute with', [for (final d in InjectionAdmin.diluents) _chip('diluent', d.value, d.short, tip: d.plain)]),
        if (_a['diluent'] != null)
          _group('Amount', [for (final ml in InjectionAdmin.diluentMls) _chip('diluentMl', ml, '$ml ml')]),
      ] else ...[
        _group('How fast', [for (final u in InjectionAdmin.rateUnits) _chip('rateUnit', u.value, u.short, tip: u.plain)]),
        if (_a['rateUnit'] != null && _a['rateUnit'] != 'fast')
          SizedBox(
            width: 180,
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
        const SizedBox(height: Gsp.sp2),
        Text(
          'Injections given into this drip are set on the injection itself ("In drip").',
          style: GText.caption(c.textMuted),
        ),
      ],
      const SizedBox(height: Gsp.sp2),
      Container(
        padding: const EdgeInsets.all(Gsp.sp3),
        decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(8), border: Border.all(color: c.border)),
        child: Row(children: [
          Icon(GIcons.dispensary, size: 16, color: c.textSecondary),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Text(
              summary.isEmpty ? 'Nothing set yet. The dispenser sees only the medicine.' : 'The dispenser sees: $summary',
              style: GText.body2(summary.isEmpty ? c.textMuted : c.textPrimary),
            ),
          ),
        ]),
      ),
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

    return GmwfDialog(
      icon: GIcons.medicine,
      title: 'How to give',
      subtitle: InjectionAdmin.labelOf(widget.line),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: body),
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
}
