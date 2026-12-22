// lib/widgets/erp/office_erp.dart
//
// The shared ERP frame for the admin / finance side (Finance, Users, Staff,
// Branches …), adapted from the School ERP kit (school/widgets/erp/school_erp.dart,
// redesign of 2026-11-17: "look like an ERP, not a mobile app"). School and
// madrassa keep their own kits; this file imports neither.
//
//   OfficeErpPage       breadcrumb · title + actions · tabs · stat strip · body
//                       (inside the executive shell the title row is dropped:
//                       one header rule; only actions + tabs stay, in a slim row)
//   OfficeErpStatStrip  one bordered strip of compact figures (not big cards)
//   OfficeErpCard       a bordered work area with a title bar and toolbar
//   OfficeErpToolbar    search + filters + actions in one line
//   OfficeErpTable<T>   dense grid: sortable columns, sticky header, hover,
//                       selected row, paging footer ("1–25 of 312")
//   OfficeErpDetailPanel / OfficeErpFacts  the right-hand record panel
//
//   OfficeErpChip       small status pill (tone at 12 % + tone text)
//   OfficeErpAllBranchesNotice  banner shown when a write needs one branch
//   OfficeErp.showDetail  right panel on wide screens, bottom sheet on narrow
//
// Built only on gmwf_ui (follows the user's app theme: GMWF / Nexus / Twilight,
// light or dark). Directional icons come from GIcons, so they mirror in Urdu.

import 'package:gmwf/theme/theme_cache.dart';
import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:flutter/rendering.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../pages/home/home_module_host.dart';

/// Desktop density used across the ERP screens.
abstract final class OfficeErp {
  static const double rowHeight = 44;
  static const double headerHeight = 38;
  static const double pagePad = Gsp.sp5;
  static const double panelWidth = 400;
  static const BorderRadius radius = BorderRadius.all(Radius.circular(8));

  /// True when there is room for a table plus a side panel.
  static bool wide(BuildContext context) => MediaQuery.sizeOf(context).width >= 1100;

  /// Below this width a toolbar is two short rows and a table is a compact list.
  static const double phoneWidth = 600;

  /// Small buttons for phone toolbars. One ThemeData per app theme (never a new one
  /// per build: that re-themes everything below).
  static ThemeData phoneTheme(BuildContext context) {
    final theme = Theme.of(context);
    final c = context.comfort;
    return ThemeCache.memo('erpPhone|${identityHashCode(theme)}', () {
      ButtonStyle small(ButtonStyle? base, Color text) => (base ?? const ButtonStyle()).merge(ButtonStyle(
            minimumSize: const WidgetStatePropertyAll(Size(0, 34)),
            padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: Gsp.sp3)),
            textStyle: WidgetStatePropertyAll(GText.label(text)),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
          ));
      return theme.copyWith(
        visualDensity: VisualDensity.compact,
        filledButtonTheme: FilledButtonThemeData(style: small(theme.filledButtonTheme.style, c.onBrand)),
        outlinedButtonTheme: OutlinedButtonThemeData(style: small(theme.outlinedButtonTheme.style, c.textPrimary)),
        textButtonTheme: TextButtonThemeData(style: small(theme.textButtonTheme.style, c.brand)),
        iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(iconSize: 20, minimumSize: const Size(34, 34))),
      );
    });
  }

  /// True for the consolidated "All Branches" scope ('all', 'global', empty).
  static bool isAllBranches(String? branchId) {
    final b = (branchId ?? '').trim().toLowerCase();
    return b.isEmpty || b == 'all' || b == 'global';
  }

  /// On narrow screens the record panel opens as a bottom sheet (the caller
  /// shows it in [OfficeErpMasterDetail] on wide screens instead).
  static Future<void> showDetail(BuildContext context, Widget Function(BuildContext sheetContext) panel) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * 0.85,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gsp.sp3, 0, Gsp.sp3, Gsp.sp3),
          child: panel(sheetContext),
        ),
      ),
    );
  }

  /// Snack bar used when an action needs one branch but "All Branches" is picked.
  static void needBranch(BuildContext context, {String action = 'do this'}) {
    toast.AppToast.fromSnackBar(
      SnackBar(content: Text('Pick one branch in the top bar to $action. "All Branches" is view only.')),
    );
  }
}

/// Small status pill: tone at 12 % with tone-coloured text.
class OfficeErpChip extends StatelessWidget {
  const OfficeErpChip(this.label, {super.key, this.color, this.icon});
  final String label;
  final Color? color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final tone = color ?? context.comfort.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: Gr.chip),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 12, color: tone), const SizedBox(width: 4)],
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w600))),
      ]),
    );
  }
}

/// Slim info banner for the "All Branches" scope: reading is fine, writing
/// needs one branch.
class OfficeErpAllBranchesNotice extends StatelessWidget {
  const OfficeErpAllBranchesNotice({super.key, this.message});
  final String? message;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.info.withValues(alpha: 0.10),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.info.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        Icon(GIcons.globe, size: 16, color: c.info),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: Text(
            message ?? 'Showing all branches. Pick one branch in the top bar to add or change records.',
            style: GText.caption(c.textSecondary),
          ),
        ),
      ]),
    );
  }
}

// ── Page ────────────────────────────────────────────────────────────────────

/// Put above pages whose parent screen already shows the title (for example the
/// Server dashboard top bar with its breadcrumb). [OfficeErpPage] then drops its
/// own title row, the same as inside the executive shell (one header rule).
class OfficeErpOuterHeader extends InheritedWidget {
  const OfficeErpOuterHeader({super.key, required super.child});

  static bool present(BuildContext context) => context.getInheritedWidgetOfExactType<OfficeErpOuterHeader>() != null;

  @override
  bool updateShouldNotify(OfficeErpOuterHeader oldWidget) => false;
}

/// The one Back button of a standalone page: an outlined "← Back" (icon + word), placed by
/// [OfficeErpPage.onBack] at the start of the header. [GIcons.back] flips in Urdu by itself.
class OfficeErpBackButton extends StatelessWidget {
  const OfficeErpBackButton({super.key, required this.onPressed, this.label = 'Back'});

  final VoidCallback onPressed;
  final String label;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
        key: const ValueKey('office_erp_back'),
        onPressed: onPressed,
        icon: const Icon(GIcons.back, size: 16),
        label: Text(label),
      );
}

/// A secondary header action (refresh, export, a view toggle …). [OfficeErpPage]
/// shows these as a compact icon-button group (label as tooltip) and folds them
/// into one "More" (⋮) menu when the header row is too narrow, so tabs and the
/// one primary button keep their room (user, 2026-12-03).
class OfficeErpAction {
  const OfficeErpAction({required this.label, required this.icon, this.onPressed, this.selected = false, this.busy = false});
  final String label;
  final IconData icon;

  /// Null = disabled.
  final VoidCallback? onPressed;

  /// Drawn as "on" (a toggle such as a shown calendar).
  final bool selected;

  /// Shows a small spinner and is disabled while true.
  final bool busy;
}

class OfficeErpPage extends StatelessWidget {
  const OfficeErpPage({
    super.key,
    required this.title,
    required this.child,
    this.breadcrumbs = const [],
    this.subtitle,
    this.icon,
    this.actions = const [],
    this.menuActions = const [],
    this.filters = const [],
    this.tabs,
    this.stats,
    this.banner,
    this.scroll = false,
    this.flush = false,
    this.onBack,
    this.backLabel = 'Back',
  });

  final String title;
  final String? subtitle;
  final IconData? icon;

  /// Back (user, 2026-12-09: "the back button is on the wrong place"): drawn at the START of
  /// the title row, before the icon and title, never among the actions at the end. Only on a
  /// standalone (pushed) page: inside the executive shell the sidebar navigates, so it is not
  /// shown there. Pass null for no back button.
  final VoidCallback? onBack;
  final String backLabel;

  /// e.g. ['School', 'Academics'] → "School › Academics › <title>".
  final List<String> breadcrumbs;

  /// Shown as given at the end of the header row (keep it to one primary button
  /// plus small status widgets).
  final List<Widget> actions;

  /// Secondary actions: an icon group, or a ⋮ menu when the row is too narrow.
  final List<OfficeErpAction> menuActions;

  /// Page-wide filters (branch, department …) shown in the header row, before
  /// the actions, instead of on a row of their own.
  final List<Widget> filters;
  final Widget? tabs;
  final Widget? stats;
  final Widget? banner;
  final Widget child;

  /// Scroll the whole body (forms, dashboards) instead of letting [child]
  /// fill the remaining height (tables).
  final bool scroll;

  /// No padding around [child] (older screens that bring their own layout).
  final bool flush;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final narrow = MediaQuery.sizeOf(context).width < 700;
    final pad = narrow ? Gsp.sp4 : OfficeErp.pagePad;

    // Compact desktop header: one line of title (breadcrumb + subtitle in
    // small type beside it) and small action buttons, then tabs.
    final theme = Theme.of(context);
    final compactTheme = theme.copyWith(
        visualDensity: VisualDensity.compact,
        filledButtonTheme: FilledButtonThemeData(
          style: (theme.filledButtonTheme.style ?? const ButtonStyle()).merge(FilledButton.styleFrom(
            minimumSize: const Size(0, 34),
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
            textStyle: GText.label(c.onBrand),
          )),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: (theme.outlinedButtonTheme.style ?? const ButtonStyle()).merge(OutlinedButton.styleFrom(
            minimumSize: const Size(0, 34),
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
            textStyle: GText.label(c.textPrimary),
          )),
        ),
        iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(iconSize: 20, minimumSize: const Size(34, 34))),
    );
    final hasTrailing = actions.isNotEmpty || filters.isNotEmpty || menuActions.isNotEmpty;
    // Standalone title row: filters · icon group (⋮ on narrow screens) · actions.
    final compactActions = Theme(
      data: compactTheme,
      child: Builder(
        builder: (context) => Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [
          ...filters,
          if (menuActions.isNotEmpty) narrow ? _menuMoreButton(context) : _menuIconGroup(context),
          ...actions,
        ]),
      ),
    );

    // One header (user rule 2026-11-17): inside the executive shell the shell
    // already shows the title, so only tabs, filters and actions stay, in a
    // slim row. Tabs always keep their full width (user, 2026-12-03: a tab
    // read "Offboa…"): when the row is too narrow the secondary actions fold
    // into ⋮, and only if that is still too wide the controls move onto a
    // line above the tabs.
    final hosted = HomeModuleHost.isModuleRoot(context) || OfficeErpOuterHeader.present(context);
    final Widget? header;
    if (hosted) {
      // A sub-page inside a module (e.g. Biometric devices inside Account) still gets its
      // Back, at the start of the slim row before the tabs.
      final Widget? lead = onBack == null
          ? tabs
          : Row(mainAxisSize: MainAxisSize.min, children: [
              OfficeErpBackButton(onPressed: onBack!, label: backLabel),
              if (tabs != null) ...[const SizedBox(width: Gsp.sp3), Flexible(child: tabs!)],
            ]);
      header = (!hasTrailing && lead == null)
          ? null
          : Container(
              decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
              padding: EdgeInsets.fromLTRB(pad, tabs == null ? Gsp.sp2 : Gsp.sp1, pad, tabs == null ? Gsp.sp2 : 0),
              child: Theme(
                data: compactTheme,
                child: Builder(
                  builder: (context) => _OfficeErpHeaderBar(
                    lead: lead,
                    note: subtitle == null
                        ? null
                        : Tooltip(
                            message: subtitle!,
                            waitDuration: const Duration(milliseconds: 500),
                            child: Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                          ),
                    filters: filters.isEmpty
                        ? null
                        : Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: filters),
                    menuIcons: menuActions.isEmpty ? null : _menuIconGroup(context),
                    menuMore: menuActions.isEmpty ? null : _menuMoreButton(context),
                    actions: actions.isEmpty
                        ? null
                        : Row(mainAxisSize: MainAxisSize.min, children: [
                            for (final (i, a) in actions.indexed) ...[if (i > 0) const SizedBox(width: Gsp.sp2), a],
                          ]),
                  ),
                ),
              ),
            );
    } else {
      header = Container(
      decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
      padding: EdgeInsets.fromLTRB(pad, Gsp.sp2 + 2, pad, tabs == null ? Gsp.sp2 + 2 : 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Gsp.sp4,
          runSpacing: Gsp.sp2,
          children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              if (onBack != null) ...[
                Theme(data: compactTheme, child: OfficeErpBackButton(onPressed: onBack!, label: backLabel)),
                const SizedBox(width: Gsp.sp3),
              ],
              if (icon != null) ...[GModuleTile(icon: icon!, size: 28), const SizedBox(width: Gsp.sp2 + 2)],
              Flexible(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  if (breadcrumbs.isNotEmpty)
                    Text(breadcrumbs.join('  ›  '), style: GText.caption(c.textMuted).copyWith(fontSize: 11)),
                  Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                    // A long title on a phone shortens with "…" instead of running out.
                    Flexible(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.h3(c.textPrimary))),
                    if (subtitle != null && !narrow) ...[
                      const SizedBox(width: Gsp.sp3),
                      Flexible(child: Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted))),
                    ],
                  ]),
                ]),
              ),
            ]),
            if (hasTrailing) compactActions,
          ],
        ),
        if (tabs != null) ...[const SizedBox(height: Gsp.sp1), tabs!],
      ]),
    );
    }

    final top = <Widget>[
      if (banner != null) ...[banner!, const SizedBox(height: Gsp.sp2)],
      if (stats != null) ...[stats!, const SizedBox(height: Gsp.sp3)],
    ];

    return ColoredBox(
      color: c.background,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ?header,
        Expanded(
          child: flush
              ? child
              : scroll
              ? SingleChildScrollView(
                  padding: EdgeInsets.all(pad),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...top, child]),
                )
              : Padding(
                  padding: EdgeInsets.fromLTRB(pad, pad, pad, Gsp.sp3),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...top, Expanded(child: child)]),
                ),
        ),
      ]),
    );
  }

  /// Secondary actions as small buttons WITH their label (user, 2026-12-05: icons alone are not
  /// understood without hovering). Narrow rows still fold them into the ⋮ menu.
  Widget _menuIconGroup(BuildContext context) {
    final c = context.comfort;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      for (final (i, a) in menuActions.indexed) ...[
        if (i > 0) const SizedBox(width: Gsp.sp1),
        TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: a.selected ? c.brand : c.textPrimary,
            backgroundColor: a.selected ? c.brandSoft : null,
            minimumSize: const Size(0, 34),
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2 + 2),
            textStyle: GText.label(c.textPrimary),
          ),
          onPressed: a.busy ? null : a.onPressed,
          icon: a.busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(a.icon, size: 18, color: a.selected ? c.brand : c.textSecondary),
          label: Text(a.label),
        ),
      ],
    ]);
  }

  /// The same secondary actions folded into one ⋮ menu.
  Widget _menuMoreButton(BuildContext context) {
    final c = context.comfort;
    return PopupMenuButton<int>(
      tooltip: 'More actions',
      icon: const Icon(GIcons.more, size: 20),
      onSelected: (i) {
        final a = menuActions[i];
        if (!a.busy) a.onPressed?.call();
      },
      itemBuilder: (_) => [
        for (final (i, a) in menuActions.indexed)
          PopupMenuItem<int>(
            value: i,
            enabled: !a.busy && a.onPressed != null,
            height: 40,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              a.busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(a.icon, size: 18, color: a.selected ? c.brand : c.textSecondary),
              const SizedBox(width: Gsp.sp3),
              Text(a.label, style: GText.body2(a.selected ? c.brand : c.textPrimary)),
            ]),
          ),
      ],
    );
  }
}

// ── Header row layout ───────────────────────────────────────────────────────

enum _HeaderSlot { lead, note, filters, menuIcons, menuMore, actions }

/// The hosted header row: [lead] (tabs) at the start at its full width, then
/// [note] (subtitle, only when at least 120 px are left), and at the end
/// [filters] · menu · [actions]. The menu is [menuIcons] when everything fits
/// on one line, else [menuMore] (⋮). If even that does not fit, the controls go
/// on a first line and the tabs on a second one (tabs stay at the bottom edge).
/// Start / end follow the text direction, so the row mirrors in Urdu.
class _OfficeErpHeaderBar extends SlottedMultiChildRenderObjectWidget<_HeaderSlot, RenderBox> {
  const _OfficeErpHeaderBar({this.lead, this.note, this.filters, this.menuIcons, this.menuMore, this.actions});
  final Widget? lead;
  final Widget? note;
  final Widget? filters;
  final Widget? menuIcons;
  final Widget? menuMore;
  final Widget? actions;

  @override
  Iterable<_HeaderSlot> get slots => _HeaderSlot.values;

  @override
  Widget? childForSlot(_HeaderSlot slot) => switch (slot) {
        _HeaderSlot.lead => lead,
        _HeaderSlot.note => note,
        _HeaderSlot.filters => filters,
        _HeaderSlot.menuIcons => menuIcons,
        _HeaderSlot.menuMore => menuMore,
        _HeaderSlot.actions => actions,
      };

  @override
  _RenderOfficeErpHeaderBar createRenderObject(BuildContext context) => _RenderOfficeErpHeaderBar(Directionality.of(context));

  @override
  void updateRenderObject(BuildContext context, _RenderOfficeErpHeaderBar renderObject) {
    renderObject.textDirection = Directionality.of(context);
  }
}

class _RenderOfficeErpHeaderBar extends RenderBox with SlottedContainerRenderObjectMixin<_HeaderSlot, RenderBox> {
  _RenderOfficeErpHeaderBar(this._textDirection);

  static const double _gap = Gsp.sp2;
  static const double _bigGap = Gsp.sp3;
  static const double _minNote = 120;

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  /// Children painted / hit-tested after the last layout.
  final List<RenderBox> _shown = <RenderBox>[];

  RenderBox? _slot(_HeaderSlot s) => childForSlot(s);

  double _trailWidth(List<RenderBox> items) =>
      items.isEmpty ? 0 : items.fold<double>(0, (a, b) => a + b.size.width) + _gap * (items.length - 1);

  @override
  void performLayout() {
    final lead = _slot(_HeaderSlot.lead);
    final note = _slot(_HeaderSlot.note);
    final filters = _slot(_HeaderSlot.filters);
    final icons = _slot(_HeaderSlot.menuIcons);
    final more = _slot(_HeaderSlot.menuMore);
    final actions = _slot(_HeaderSlot.actions);

    final maxH = constraints.maxHeight;
    final unbounded = BoxConstraints(maxHeight: maxH);
    // Natural width of the controls, so the tabs are never squeezed.
    for (final b in [filters, icons, more, actions]) {
      b?.layout(unbounded, parentUsesSize: true);
    }
    final w = constraints.maxWidth.isFinite ? constraints.maxWidth : 1600.0;

    double lw = 0, lh = 0;
    if (lead != null) {
      lead.layout(BoxConstraints(maxWidth: w, maxHeight: maxH), parentUsesSize: true);
      lw = lead.size.width;
      lh = lead.size.height;
    }

    List<RenderBox> trailWith(RenderBox? menu) => [?filters, ?menu, ?actions];
    final avail = lead == null ? w : w - lw - _bigGap;
    var trail = trailWith(icons ?? more);
    var oneLine = _trailWidth(trail) <= avail;
    if (!oneLine && more != null && _trailWidth(trailWith(more)) <= avail) {
      trail = trailWith(more);
      oneLine = true;
    } else if (!oneLine && more != null) {
      trail = trailWith(more);
    }
    if (_trailWidth(trail) > w && filters != null) {
      // Still too wide for a whole line: let the filters wrap.
      final others = _trailWidth(trail.where((b) => b != filters).toList()) + (trail.length > 1 ? _gap : 0);
      filters.layout(BoxConstraints(maxWidth: (w - others).clamp(0.0, w), maxHeight: maxH), parentUsesSize: true);
    }
    final twoLines = !oneLine && lead != null;
    final tw = _trailWidth(trail);
    final th = trail.fold<double>(0, (a, b) => b.size.height > a ? b.size.height : a);

    // Subtitle in what is left of the controls' line.
    var showNote = false;
    if (note != null) {
      final room = (twoLines || lead == null ? w : avail) - tw - (tw > 0 ? _bigGap : 0);
      if (room >= _minNote) {
        note.layout(BoxConstraints(maxWidth: room, maxHeight: maxH), parentUsesSize: true);
        showNote = true;
      } else {
        note.layout(BoxConstraints.tight(Size.zero));
      }
    }
    final nh = showNote ? note!.size.height : 0.0;

    double physX(double logicalX, double childW) => _textDirection == TextDirection.rtl ? w - logicalX - childW : logicalX;
    void place(RenderBox b, double x, double y) => (b.parentData! as BoxParentData).offset = Offset(physX(x, b.size.width), y);

    _shown.clear();
    double height;
    if (twoLines) {
      final h1 = th > nh ? th : nh;
      final y2 = h1 + Gsp.sp1;
      height = y2 + lh;
      place(lead, 0, y2);
      _shown.add(lead);
      if (showNote) {
        place(note!, 0, (h1 - nh) / 2);
        _shown.add(note);
      }
      var x = w - tw;
      for (final b in trail) {
        place(b, x, (h1 - b.size.height) / 2);
        _shown.add(b);
        x += b.size.width + _gap;
      }
    } else {
      height = [lh, th, nh].fold<double>(0, (a, b) => b > a ? b : a);
      if (lead != null) {
        // Tabs sit on the bottom edge (their underline meets the border).
        place(lead, 0, height - lh);
        _shown.add(lead);
      }
      if (showNote) {
        place(note!, lead == null ? 0 : lw + _bigGap, (height - nh) / 2);
        _shown.add(note);
      }
      var x = w - tw;
      for (final b in trail) {
        place(b, x, (height - b.size.height) / 2);
        _shown.add(b);
        x += b.size.width + _gap;
      }
    }
    size = constraints.constrain(Size(w, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final b in _shown) {
      context.paintChild(b, offset + (b.parentData! as BoxParentData).offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final b in _shown.reversed) {
      final hit = result.addWithPaintOffset(
        offset: (b.parentData! as BoxParentData).offset,
        position: position,
        hitTest: (result, transformed) => b.hitTest(result, position: transformed),
      );
      if (hit) return true;
    }
    return false;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) => _shown.forEach(visitor);

  @override
  double computeMinIntrinsicWidth(double height) => 0;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      children.fold<double>(0, (a, b) => a + b.getMaxIntrinsicWidth(height)) + _bigGap;

  @override
  double computeMinIntrinsicHeight(double width) => computeMaxIntrinsicHeight(width);

  @override
  double computeMaxIntrinsicHeight(double width) =>
      children.fold<double>(0, (a, b) {
        final h = b.getMaxIntrinsicHeight(double.infinity);
        return h > a ? h : a;
      });

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      constraints.constrain(Size(constraints.maxWidth.isFinite ? constraints.maxWidth : computeMaxIntrinsicWidth(double.infinity),
          computeMaxIntrinsicHeight(constraints.maxWidth)));
}

/// Underlined page tabs (sit at the bottom of the page header).
class OfficeErpTabs extends StatelessWidget {
  const OfficeErpTabs({super.key, required this.labels, required this.selected, required this.onChanged, this.icons, this.counts});
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onChanged;
  final List<IconData>? icons;

  /// Optional count badge per tab (null = none).
  final List<int?>? counts;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (final (i, l) in labels.indexed)
          InkWell(
            onTap: () => onChanged(i),
            child: Container(
              padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp3 - 2),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: i == selected ? c.brand : Colors.transparent, width: 2)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (icons != null && i < icons!.length) ...[
                  Icon(icons![i], size: 16, color: i == selected ? c.brand : c.textMuted),
                  const SizedBox(width: Gsp.sp2),
                ],
                Text(l, style: GText.label(i == selected ? c.brand : c.textSecondary)),
                if (counts != null && i < counts!.length && counts![i] != null) ...[
                  const SizedBox(width: Gsp.sp2),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(color: i == selected ? c.brandSoft : c.surfaceSunken, borderRadius: Gr.chip),
                    child: Text('${counts![i]}', style: GText.caption(i == selected ? c.brand : c.textMuted)),
                  ),
                ],
              ]),
            ),
          ),
      ]),
    );
  }
}

// ── Stat strip ──────────────────────────────────────────────────────────────

class OfficeErpStat {
  const OfficeErpStat({required this.label, required this.value, this.caption, this.color, this.icon, this.onTap});
  final String label;
  final String value;
  final String? caption;
  final Color? color;
  final IconData? icon;
  final VoidCallback? onTap;
}

/// Compact figures in one bordered strip, split by hairlines.
///
/// Layout (user, 2026-12-03: "Holiday" alone on a second row):
/// * one row whenever the screen is a desktop (≥ 1100 px) or every tile gets at
///   least 150 px; below 210 px a tile goes dense (smaller icon and padding);
/// * on narrow screens a grid only when the tiles fill every row exactly (no
///   orphan tile), otherwise one row that scrolls sideways.
/// A caption that does not fit is cut, and the full text is in the tooltip.
class OfficeErpStatStrip extends StatelessWidget {
  const OfficeErpStatStrip(this.stats, {super.key});
  final List<OfficeErpStat> stats;

  static const double _roomyTile = 210;
  static const double _minTile = 150;
  static const double _scrollTile = 170;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (stats.isEmpty) return const SizedBox.shrink();
    final desktop = MediaQuery.sizeOf(context).width >= 1100;
    // One slim bordered bar (about 56 px high), not a row of big cards, so
    // the table below keeps most of the screen.
    return LayoutBuilder(builder: (context, box) {
      final n = stats.length;
      final perTile = (box.maxWidth - (n - 1)) / n;
      final oneRow = desktop || perTile >= _minTile;
      final decoration = BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border));
      if (oneRow) {
        final dense = perTile < _roomyTile;
        return Container(
          decoration: decoration,
          clipBehavior: Clip.antiAlias,
          child: IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (i, s) in stats.indexed) ...[
                if (i > 0) VerticalDivider(width: 1, thickness: 1, color: c.border),
                Expanded(child: _StatCell(stat: s, dense: dense)),
              ],
            ]),
          ),
        );
      }
      // Narrow: a grid only if the columns divide the tiles evenly.
      var cols = 0;
      for (var k = (box.maxWidth / _minTile).floor().clamp(1, n); k >= 2; k--) {
        if (n % k == 0) {
          cols = k;
          break;
        }
      }
      if (cols == 0) {
        return Container(
          decoration: decoration,
          clipBehavior: Clip.antiAlias,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final (i, s) in stats.indexed) ...[
                  if (i > 0) VerticalDivider(width: 1, thickness: 1, color: c.border),
                  SizedBox(width: _scrollTile, child: _StatCell(stat: s, dense: true)),
                ],
              ]),
            ),
          ),
        );
      }
      // Floor so rounding never pushes the last cell onto a new line.
      final w = ((box.maxWidth - 2) / cols).floorToDouble();
      return Container(
        decoration: decoration,
        clipBehavior: Clip.antiAlias,
        child: Wrap(children: [
          for (final (i, s) in stats.indexed)
            Container(
              width: w,
              decoration: BoxDecoration(
                border: BorderDirectional(
                  start: i % cols == 0 ? BorderSide.none : BorderSide(color: c.border),
                  top: i < cols ? BorderSide.none : BorderSide(color: c.border),
                ),
              ),
              child: _StatCell(stat: s, dense: w < _roomyTile),
            ),
        ]),
      );
    });
  }
}

class _StatCell extends StatelessWidget {
  const _StatCell({required this.stat, this.dense = false});
  final OfficeErpStat stat;

  /// Narrow tile: smaller icon and padding, so a row of six still fits.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final color = stat.color ?? c.brand;
    final box = dense ? 24.0 : 30.0;
    // Value and caption share one line; the value keeps priority and only the
    // caption's end is cut (the full text is in the tooltip).
    final valueLine = Text.rich(
      TextSpan(children: [
        TextSpan(
          text: stat.value,
          style: GText.body1Bold(c.textPrimary).copyWith(fontSize: dense ? 15 : 17, fontFeatures: const [FontFeature.tabularFigures()]),
        ),
        if (stat.caption != null) TextSpan(text: '  ${stat.caption!}', style: GText.caption(c.textMuted)),
      ]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final cell = InkWell(
      onTap: stat.onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: dense ? Gsp.sp2 : Gsp.sp3, vertical: Gsp.sp2),
        child: Row(children: [
          Container(
            width: box,
            height: box,
            decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
            child: Icon(stat.icon ?? GIcons.chart, size: dense ? 14 : 16, color: color),
          ),
          SizedBox(width: dense ? Gsp.sp2 : Gsp.sp3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(stat.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
              valueLine,
            ]),
          ),
        ]),
      ),
    );
    if (stat.caption == null && !dense) return cell;
    return Tooltip(
      message: [
        '${stat.label}: ${stat.value}',
        if (stat.caption != null) stat.caption!,
      ].join('\n'),
      waitDuration: const Duration(milliseconds: 500),
      child: cell,
    );
  }
}

// ── Card & toolbar ──────────────────────────────────────────────────────────

/// A bordered work area. With a fixed height parent the [child] fills it.
class OfficeErpCard extends StatelessWidget {
  const OfficeErpCard({
    super.key,
    required this.child,
    this.title,
    this.subtitle,
    this.actions = const [],
    this.toolbar,
    this.footer,
    this.padding = EdgeInsets.zero,
    this.expand = true,
  });

  final String? title;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? toolbar;
  final Widget? footer;
  final Widget child;
  final EdgeInsetsGeometry padding;

  /// Let [child] take the remaining height (tables). False = size to content.
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final body = Padding(padding: padding, child: child);
    // Phones: the buttons go on their own line under the title (beside it
    // they ran out of the card at 400 px). Screen width, not a LayoutBuilder,
    // so cards inside IntrinsicHeight keep working.
    final stackActions = actions.isNotEmpty && MediaQuery.sizeOf(context).width < OfficeErp.phoneWidth;
    final titleBlock = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (title != null) Text(title!, style: GText.body1Bold(c.textPrimary)),
      if (subtitle != null) Text(subtitle!, style: GText.caption(c.textMuted)),
    ]);
    return Container(
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (title != null || actions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp3, Gsp.sp3),
            child: stackActions
                ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                    if (title != null || subtitle != null) ...[titleBlock, const SizedBox(height: Gsp.sp2)],
                    Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: actions),
                  ])
                : Row(children: [
                    Expanded(child: titleBlock),
                    ...actions,
                  ]),
          ),
        if (toolbar != null) ...[
          if (title != null || actions.isNotEmpty) Divider(height: 1, color: c.border),
          Padding(padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2), child: toolbar),
        ],
        if (title != null || actions.isNotEmpty || toolbar != null) Divider(height: 1, color: c.border),
        if (expand) Expanded(child: body) else body,
        if (footer != null) ...[Divider(height: 1, color: c.border), footer!],
      ]),
    );
  }
}

/// Search + filters + trailing actions in one wrapping line.
class OfficeErpToolbar extends StatelessWidget {
  const OfficeErpToolbar({super.key, this.search, this.searchHint = 'Search', this.onSearch, this.filters = const [], this.trailing = const []});
  final TextEditingController? search;
  final String searchHint;
  final ValueChanged<String>? onSearch;
  final List<Widget> filters;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final searchBox = search == null
          ? null
          : SizedBox(
              width: box.maxWidth < 600 ? box.maxWidth : 300,
              height: 38,
              child: TextField(
                controller: search,
                onChanged: onSearch,
                style: GText.body2(context.comfort.textPrimary),
                decoration: InputDecoration(
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  prefixIcon: const Icon(GIcons.search, size: 18),
                  hintText: searchHint,
                  suffixIcon: search!.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(GIcons.close, size: 16),
                          onPressed: () {
                            search!.clear();
                            onSearch?.call('');
                          },
                        ),
                ),
              ),
            );
      // Phones (user, 2026-12-08: "a lot of things are way too big", filters filled the
      // screen and pushed the list off it): the search box, then ONE line of small
      // filters and buttons that scrolls sideways. Two short rows, whatever the count.
      if (box.maxWidth < OfficeErp.phoneWidth && (filters.isNotEmpty || trailing.isNotEmpty)) {
        final items = [...filters, ...trailing];
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          if (searchBox != null) ...[searchBox, const SizedBox(height: Gsp.sp2)],
          Theme(
            data: OfficeErp.phoneTheme(context),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (final (i, w) in items.indexed) ...[
                  if (i > 0) const SizedBox(width: Gsp.sp2),
                  w,
                ],
              ]),
            ),
          ),
        ]);
      }
      // Several trailing buttons squeezed the left side until every filter sat on
      // its own line (Donations with the detail panel open, 2026-12-03). Below
      // 1100 px: search + buttons on the first row, filters wrap on the second.
      if (trailing.length >= 2 && box.maxWidth < 1100) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, alignment: WrapAlignment.spaceBetween, children: [
            ?searchBox,
            Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: trailing),
          ]),
          if (filters.isNotEmpty) ...[
            const SizedBox(height: Gsp.sp2),
            Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: filters),
          ],
        ]);
      }
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [
            ?searchBox,
            ...filters,
          ]),
        ),
        if (trailing.isNotEmpty) ...[
          const SizedBox(width: Gsp.sp2),
          Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: trailing),
        ],
      ]);
    });
  }
}

/// A compact dropdown filter for toolbars ("Class: All ▾").
class OfficeErpFilter<T> extends StatelessWidget {
  const OfficeErpFilter({super.key, required this.label, required this.value, required this.options, required this.onChanged, this.width = 150});
  final String label;
  final T value;

  /// value → text.
  final Map<T, String> options;
  final ValueChanged<T> onChanged;
  final double width;

  // Shared dropdown look (gmwf_select.dart, 2026-12-05): "Label: value ▾", tick on the
  // chosen row, search box on long lists. [width] is kept for callers; the button sizes
  // itself to its text.
  @override
  Widget build(BuildContext context) {
    return GmwfSelect<T>(
      label: label,
      height: 38,
      value: options.containsKey(value) ? value : options.keys.first,
      items: [for (final e in options.entries) GmwfSelectItem<T>(e.key, e.value)],
      onChanged: onChanged,
    );
  }
}

/// Show / hide filter (user, 2026-12-02: "what if I want to NOT see a few of those roles").
///
/// A toolbar control that opens a tick list: ticked values are shown, unticked ones are
/// hidden. It keeps the set of HIDDEN values, so a value that appears later (a new role)
/// is shown by default. "Only" on a row shows just that value; Show all clears the filter.
/// With [storageKey] the choice is remembered on this PC (`app_settings`).
///
/// Use it wherever a list has a small set of values the user may want to leave out
/// (roles, departments, sessions, categories, statuses). [OfficeErpFilter] stays for a
/// single either-or choice (e.g. which branch to look at).
class OfficeErpPickFilter extends StatelessWidget {
  const OfficeErpPickFilter({
    super.key,
    required this.label,
    required this.options,
    required this.hidden,
    required this.onChanged,
    this.counts,
    this.storageKey,
    this.width = 180,
  });

  final String label;

  /// value → text, in display order.
  final Map<String, String> options;

  /// Values currently hidden.
  final Set<String> hidden;
  final ValueChanged<Set<String>> onChanged;

  /// Optional: how many rows each value has (shown beside it).
  final Map<String, int>? counts;

  /// When set, the hidden values are saved under this key and can be read back with
  /// [loadHidden].
  final String? storageKey;
  final double width;

  static String _boxKey(String storageKey) => 'erp_hidden_$storageKey';

  /// The hidden values saved for [storageKey] on this PC (empty when none).
  static Set<String> loadHidden(String storageKey) {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final v = Hive.box('app_settings').get(_boxKey(storageKey));
        if (v is List) return v.map((e) => e.toString()).toSet();
      }
    } catch (_) {}
    return <String>{};
  }

  static void _save(String? storageKey, Set<String> hidden) {
    if (storageKey == null) return;
    try {
      if (Hive.isBoxOpen('app_settings')) Hive.box('app_settings').put(_boxKey(storageKey), hidden.toList());
    } catch (_) {}
  }

  void _apply(Set<String> next) {
    _save(storageKey, next);
    onChanged(next);
  }

  Future<void> _open(BuildContext context) async {
    var working = {...hidden}..retainAll(options.keys);
    var query = '';
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
        final c = ctx.comfort;
        void change(Set<String> next) {
          // At least one value always stays shown (user, 2026-12-03: "Hide all" left the
          // Users screen at "0 of 17" with an empty list that looked broken).
          if (options.isNotEmpty && options.keys.every(next.contains)) return;
          setLocal(() => working = next);
          _apply({...next});
        }

        final shown = options.entries
            .where((e) => query.isEmpty || e.value.toLowerCase().contains(query))
            .toList();
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360, maxHeight: 520),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('Show $label', style: GText.h3(c.textPrimary)),
                      Text('Untick what you do not want to see',
                          style: GText.caption(c.textSecondary)),
                    ]),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(ctx),
                    icon: Icon(Icons.close_rounded, color: c.textSecondary),
                  ),
                ]),
              ),
              if (options.length > 8)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: TextField(
                    autofocus: true,
                    style: GText.body2(c.textPrimary),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Search $label',
                      prefixIcon: Icon(Icons.search_rounded, size: 18, color: c.textMuted),
                    ),
                    onChanged: (v) => setLocal(() => query = v.trim().toLowerCase()),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                child: Row(children: [
                  TextButton(onPressed: working.isEmpty ? null : () => change({}), child: const Text('Show all')),
                  const Spacer(),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text('${options.length - working.length} of ${options.length} shown',
                        style: GText.caption(c.textMuted)),
                  ),
                ]),
              ),
              Divider(height: 1, color: c.border),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [
                    for (final e in shown)
                      InkWell(
                        onTap: () => change(
                          working.contains(e.key) ? ({...working}..remove(e.key)) : {...working, e.key},
                        ),
                        child: Container(
                          height: 40,
                          padding: const EdgeInsets.only(left: 6, right: 8),
                          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                          child: Row(children: [
                            Checkbox(
                              value: !working.contains(e.key),
                              visualDensity: VisualDensity.compact,
                              onChanged: (v) => change(
                                v == true ? ({...working}..remove(e.key)) : {...working, e.key},
                              ),
                            ),
                            Expanded(
                              child: Text(e.value,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GText.body2(working.contains(e.key) ? c.textMuted : c.textPrimary)),
                            ),
                            if (counts != null)
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Text('${counts![e.key] ?? 0}', style: GText.caption(c.textMuted)),
                              ),
                            TextButton(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                minimumSize: const Size(0, 28),
                              ),
                              onPressed: () => change(options.keys.toSet()..remove(e.key)),
                              child: const Text('Only'),
                            ),
                          ]),
                        ),
                      ),
                    if (shown.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(20),
                        child: Center(child: Text('Nothing matches', style: GText.body2(c.textMuted))),
                      ),
                  ],
                ),
              ),
            ]),
          ),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    // A choice saved earlier that hides EVERY value (old "Hide all") is reset to "show all"
    // once, so a screen never stays empty because of it.
    if (options.isNotEmpty && options.keys.every(hidden.contains)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _apply({...hidden}..removeAll(options.keys)));
    }
    final hiddenHere = hidden.where(options.containsKey).length;
    final active = hiddenHere > 0;
    final shownCount = options.length - hiddenHere;
    final String summary;
    if (!active) {
      summary = 'All';
    } else if (shownCount == 1) {
      summary = options.entries.firstWhere((e) => !hidden.contains(e.key)).value;
    } else if (hiddenHere <= 2) {
      summary = 'All but ${options.entries.where((e) => hidden.contains(e.key)).map((e) => e.value).join(', ')}';
    } else {
      summary = '$shownCount of ${options.length}';
    }
    // Same look as [OfficeErpFilter] / GmwfSelect ("Label: value ▾"), so a toolbar's
    // filters read as one row of the same control (user, 2026-12-07). [width] is kept for
    // callers; the button sizes itself to its text. Brand border while a filter is on.
    return InkWell(
      borderRadius: BorderRadius.circular(Gr.r3),
      onTap: () => _open(context),
      child: Container(
        height: 38,
        padding: EdgeInsetsDirectional.only(start: 10, end: active ? 2 : 10),
        decoration: BoxDecoration(
          color: active ? c.brandSoft : c.surface,
          borderRadius: BorderRadius.circular(Gr.r3),
          border: Border.all(color: active ? c.brand : c.border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text('$label: ', style: GText.body2(c.textSecondary)),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
          ),
          const SizedBox(width: 4),
          if (active)
            IconButton(
              tooltip: 'Show all',
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              padding: EdgeInsets.zero,
              icon: Icon(GIcons.close, size: 16, color: c.textSecondary),
              onPressed: () => _apply({...hidden}..removeAll(options.keys)),
            )
          else
            Icon(GIcons.chevronDown, size: 16, color: c.textSecondary),
        ]),
      ),
    );
  }
}

// ── Table ───────────────────────────────────────────────────────────────────

class OfficeErpColumn<T> {
  const OfficeErpColumn({
    required this.label,
    required this.cell,
    this.flex = 2,
    this.width,
    this.numeric = false,
    this.sortValue,
    this.hideBelow,
  });

  final String label;
  final Widget Function(T row) cell;
  final int flex;

  /// Fixed width instead of [flex].
  final double? width;
  final bool numeric;

  /// Makes the column sortable.
  final Comparable<Object?> Function(T row)? sortValue;

  /// Hide when the table is narrower than this.
  final double? hideBelow;
}

/// Dense data grid with sortable headers and a paging footer.
class OfficeErpTable<T> extends StatefulWidget {
  const OfficeErpTable({
    super.key,
    required this.columns,
    required this.rows,
    required this.rowKey,
    this.onRowTap,
    this.selectedKey,
    this.empty,
    this.pageSizes = const [25, 50, 100],
    this.rowHeight = OfficeErp.rowHeight,
    this.rowColor,
    this.minWidth = 0,
  });

  final List<OfficeErpColumn<T>> columns;
  final List<T> rows;
  final String Function(T row) rowKey;
  final ValueChanged<T>? onRowTap;
  final String? selectedKey;
  final Widget? empty;
  final List<int> pageSizes;
  final double rowHeight;

  /// Optional row tint (e.g. unsaved, warning).
  final Color? Function(T row)? rowColor;

  /// Scroll sideways below this width instead of squeezing columns.
  final double minWidth;

  @override
  State<OfficeErpTable<T>> createState() => _OfficeErpTableState<T>();
}

class _OfficeErpTableState<T> extends State<OfficeErpTable<T>> {
  int? _sortCol;
  bool _asc = true;
  int _page = 0;
  late int _pageSize = widget.pageSizes.first;

  // Sorting is cached: it only re-runs when the rows or the sort change, not
  // on every rebuild (hover, paging, a parent setState).
  List<T>? _sortedCache;
  Object? _sortedFor;

  List<T> get _sorted {
    final key = (identityHashCode(widget.rows), widget.rows.length, _sortCol, _asc);
    if (_sortedCache != null && _sortedFor == key) return _sortedCache!;
    final list = [...widget.rows];
    final col = _sortCol == null || _sortCol! >= widget.columns.length ? null : widget.columns[_sortCol!];
    if (col?.sortValue != null) {
      final values = {for (final r in list) r: col!.sortValue!(r)};
      list.sort((a, b) {
        final r = values[a]!.compareTo(values[b]);
        return _asc ? r : -r;
      });
    }
    _sortedFor = key;
    return _sortedCache = list;
  }

  @override
  void didUpdateWidget(covariant OfficeErpTable<T> old) {
    super.didUpdateWidget(old);
    final pages = (widget.rows.length / _pageSize).ceil();
    if (_page >= pages) _page = pages == 0 ? 0 : pages - 1;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (widget.rows.isEmpty) return widget.empty ?? const AppEmptyState(icon: GIcons.inbox, title: 'Nothing to show', compact: true);

    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth < widget.minWidth ? widget.minWidth : box.maxWidth;
      final visible = [
        for (final (i, col) in widget.columns.indexed)
          if (col.hideBelow == null || width >= col.hideBelow!) i,
      ];
      final sorted = _sorted;
      final pages = (sorted.length / _pageSize).ceil();
      final start = _page * _pageSize;
      final pageRows = sorted.sublist(start, (start + _pageSize).clamp(0, sorted.length));

      Widget cellBox(int i, Widget child) {
        final col = widget.columns[i];
        final aligned = Align(alignment: col.numeric ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart, child: child);
        return col.width != null ? SizedBox(width: col.width, child: aligned) : Expanded(flex: col.flex, child: aligned);
      }

      final header = Container(
        height: OfficeErp.headerHeight,
        color: c.surfaceSunken,
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
        child: Row(children: [
          for (final (n, i) in visible.indexed) ...[
            if (n > 0) const SizedBox(width: Gsp.sp3),
            cellBox(
              i,
              InkWell(
                onTap: widget.columns[i].sortValue == null
                    ? null
                    : () => setState(() {
                          if (_sortCol == i) {
                            _asc = !_asc;
                          } else {
                            _sortCol = i;
                            _asc = true;
                          }
                          _page = 0;
                        }),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(
                    child: Text(widget.columns[i].label.toUpperCase(),
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.overline(_sortCol == i ? c.brand : c.textMuted)),
                  ),
                  if (_sortCol == i) Icon(_asc ? GIcons.trendUp : GIcons.trendDown, size: 12, color: c.brand),
                ]),
              ),
            ),
          ],
        ]),
      );

      final body = ListView.builder(
        itemCount: pageRows.length,
        itemExtent: widget.rowHeight,
        itemBuilder: (context, r) {
          final row = pageRows[r];
          final key = widget.rowKey(row);
          final selected = key == widget.selectedKey;
          final tint = widget.rowColor?.call(row);
          // Hover is drawn by the row's own InkWell, so moving the mouse never
          // rebuilds the table (that rebuild caused lag and mouse-tracker errors).
          return RepaintBoundary(
            child: Material(
              color: selected ? c.brandSoft : tint ?? (r.isOdd ? c.surfaceSunken.withValues(alpha: 0.35) : c.surface),
              child: InkWell(
                hoverColor: c.textPrimary.withValues(alpha: 0.05),
                onTap: widget.onRowTap == null ? null : () => widget.onRowTap!(row),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: c.border),
                      left: BorderSide(color: selected ? c.brand : Colors.transparent, width: 3),
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
                  child: Row(children: [
                    for (final (n, i) in visible.indexed) ...[
                      if (n > 0) const SizedBox(width: Gsp.sp3),
                      cellBox(i, widget.columns[i].cell(row)),
                    ],
                  ]),
                ),
              ),
            ),
          );
        },
      );

      final footer = Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
        decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border))),
        child: Row(children: [
          if (box.maxWidth >= 380) Text('Rows per page', style: GText.caption(c.textMuted)),
          const SizedBox(width: Gsp.sp2),
          DropdownButton<int>(
            value: _pageSize,
            isDense: true,
            underline: const SizedBox.shrink(),
            style: GText.caption(c.textPrimary),
            items: [for (final s in widget.pageSizes) DropdownMenuItem(value: s, child: Text('$s'))],
            onChanged: (v) => setState(() {
              _pageSize = v ?? _pageSize;
              _page = 0;
            }),
          ),
          const Spacer(),
          Text('${start + 1}–${start + pageRows.length} of ${sorted.length}', style: GText.caption(c.textSecondary)),
          IconButton(
            tooltip: 'Previous page',
            visualDensity: VisualDensity.compact,
            onPressed: _page > 0 ? () => setState(() => _page--) : null,
            icon: const Icon(GIcons.back, size: 18),
          ),
          IconButton(
            tooltip: 'Next page',
            visualDensity: VisualDensity.compact,
            onPressed: _page < pages - 1 ? () => setState(() => _page++) : null,
            icon: const Icon(GIcons.forward, size: 18),
          ),
        ]),
      );

      // Phones (user, 2026-12-08: lists were cut off and needed sideways scrolling):
      // each record is a short block — the main column on top, then up to four more
      // facts, two per line with a small heading. Tapping opens the record as before.
      if (box.maxWidth < OfficeErp.phoneWidth) {
        final lead = [for (final i in visible) if (widget.columns[i].width != null && widget.columns[i].width! <= 56 && widget.columns[i].label.isEmpty) i];
        final data = [for (final i in visible) if (!lead.contains(i)) i];
        final facts = data.skip(1).take(4).toList();
        final half = (box.maxWidth - Gsp.sp3 * 2 - Gsp.sp3) / 2;
        final list = ListView.builder(
          itemCount: pageRows.length,
          itemBuilder: (context, r) {
            final row = pageRows[r];
            final selected = widget.rowKey(row) == widget.selectedKey;
            final tint = widget.rowColor?.call(row);
            return Material(
              color: selected ? c.brandSoft : tint ?? c.surface,
              child: InkWell(
                onTap: widget.onRowTap == null ? null : () => widget.onRowTap!(row),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: c.border),
                      left: BorderSide(color: selected ? c.brand : Colors.transparent, width: 3),
                    ),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Row(children: [
                      for (final i in lead) ...[
                        SizedBox(width: widget.columns[i].width, child: widget.columns[i].cell(row)),
                        const SizedBox(width: Gsp.sp2),
                      ],
                      if (data.isNotEmpty) Expanded(child: widget.columns[data.first].cell(row)),
                    ]),
                    if (facts.isNotEmpty) ...[
                      const SizedBox(height: Gsp.sp1),
                      Wrap(spacing: Gsp.sp3, runSpacing: Gsp.sp1, children: [
                        for (final i in facts)
                          SizedBox(
                            width: half,
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                              if (widget.columns[i].label.isNotEmpty)
                                Text(widget.columns[i].label.toUpperCase(),
                                    maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.overline(c.textMuted).copyWith(fontSize: 9)),
                              Align(alignment: AlignmentDirectional.centerStart, child: widget.columns[i].cell(row)),
                            ]),
                          ),
                      ]),
                    ],
                  ]),
                ),
              ),
            );
          },
        );
        return Column(children: [Expanded(child: list), footer]);
      }

      // Only the grid scrolls sideways; the paging footer always stays in view.
      final grid = Column(children: [header, Expanded(child: body)]);
      return Column(children: [
        Expanded(
          child: width > box.maxWidth
              ? LayoutBuilder(
                  builder: (context, inner) => SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(width: width, height: inner.maxHeight, child: grid),
                  ),
                )
              : grid,
        ),
        footer,
      ]);
    });
  }
}

/// Standard table cells so every grid reads the same.
abstract final class OfficeErpCell {
  static Widget text(BuildContext context, String v, {bool muted = false}) =>
      Text(v.isEmpty ? '—' : v, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: GText.body2(muted ? context.comfort.textMuted : context.comfort.textSecondary));

  static Widget primary(BuildContext context, String v, {String? sub, Widget? leading}) {
    final c = context.comfort;
    final texts = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
      if (sub != null && sub.isNotEmpty) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
    ]);
    if (leading == null) return texts;
    return Row(children: [leading, const SizedBox(width: Gsp.sp3), Expanded(child: texts)]);
  }

  static Widget mono(BuildContext context, String v, {Color? color}) =>
      Text(v.isEmpty ? '—' : v, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: GText.label(color ?? context.comfort.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]));
}

// ── Detail panel ────────────────────────────────────────────────────────────

/// The right-hand record panel: header (avatar, title, chips, close), action
/// bar, then scrolling sections.
class OfficeErpDetailPanel extends StatelessWidget {
  const OfficeErpDetailPanel({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.leading,
    this.chips = const [],
    this.actions = const [],
    this.onClose,
    this.scrollController,
    this.titleWidget,
    this.belowHeader,
  });

  final String title;

  /// Replaces the plain [title] text (e.g. an Urdu title in Nastaliq).
  final Widget? titleWidget;
  final String? subtitle;
  final Widget? leading;
  final List<Widget> chips;
  final List<Widget> actions;
  final List<Widget> children;
  final VoidCallback? onClose;
  final ScrollController? scrollController;

  /// Stays under the header while the body scrolls (e.g. the tabs of a record with several
  /// topics, as in Branches management).
  final Widget? belowHeader;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          color: c.surfaceSunken,
          padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp4, Gsp.sp2, Gsp.sp3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (leading != null) ...[leading!, const SizedBox(width: Gsp.sp3)],
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                titleWidget ?? Text(title, style: GText.h3(c.textPrimary)),
                if (subtitle != null) Text(subtitle!, style: GText.body2(c.textSecondary)),
                if (chips.isNotEmpty) ...[
                  const SizedBox(height: Gsp.sp2),
                  Wrap(spacing: Gsp.sp1, runSpacing: Gsp.sp1, children: chips),
                ],
              ]),
            ),
            if (onClose != null) IconButton(tooltip: 'Close', onPressed: onClose, icon: const Icon(GIcons.close)),
          ]),
        ),
        if (actions.isNotEmpty)
          Container(
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border), bottom: BorderSide(color: c.border))),
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
            child: Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: actions),
          ),
        if (belowHeader != null)
          Container(
            decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2),
            child: belowHeader,
          ),
        Expanded(
          child: ListView(
            controller: scrollController,
            padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp2, Gsp.sp4, Gsp.sp4),
            children: children,
          ),
        ),
      ]),
    );
  }
}

/// A titled group of label / value rows inside a detail panel.
class OfficeErpFacts extends StatelessWidget {
  const OfficeErpFacts({super.key, required this.title, required this.facts, this.trailing});
  final String title;

  /// label → value (empty values show "—").
  final List<(String, String)> facts;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
        child: Row(children: [
          Expanded(child: Text(title.toUpperCase(), style: GText.overline(c.textMuted))),
          ?trailing,
        ]),
      ),
      Container(
        decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
        child: Column(children: [
          for (final (i, f) in facts.indexed)
            Container(
              decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 120, child: Text(f.$1, style: GText.caption(c.textMuted))),
                // Values can be selected and copied (user, 2026-12-12).
                Expanded(child: SelectableText(f.$2.isEmpty ? '—' : f.$2, style: GText.body2(c.textPrimary))),
                if (f.$2.trim().isNotEmpty && f.$2.trim() != '—')
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () async {
                      await Clipboard.setData(ClipboardData(text: f.$2.trim()));
                      toast.AppToast.show(message: '${f.$1} copied', kind: toast.GToastKind.success);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.copy_rounded, size: 13, color: c.textMuted),
                        const SizedBox(width: 3),
                        Text('Copy', style: GText.caption(c.textMuted)),
                      ]),
                    ),
                  ),
              ]),
            ),
        ]),
      ),
    ]);
  }
}

/// Table + detail panel side by side on wide screens; table only otherwise
/// (the caller opens the panel as a bottom sheet).
class OfficeErpMasterDetail extends StatelessWidget {
  const OfficeErpMasterDetail({super.key, required this.master, this.detail});
  final Widget master;
  final Widget? detail;

  @override
  Widget build(BuildContext context) {
    // Same tree with or without the panel: the master stays at Row › Expanded, so
    // opening / closing a record keeps the table's scroll position, page and sort
    // (it jumped to the top before, user 2026-12-03).
    final show = detail != null && OfficeErp.wide(context);
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(child: master),
      if (show) ...[
        const SizedBox(width: Gsp.sp4),
        SizedBox(width: OfficeErp.panelWidth, child: detail),
      ],
    ]);
  }
}
