// lib/widgets/gmwf_select.dart
//
// One dropdown / filter look for the whole app (user, 2026-12-05: "do we need
// better drop down and filter designs"). The closed button always says what it
// filters ("Type: Tablet"), so nobody has to hover to understand it; the menu
// shows a tick on the chosen item, optional counts and colour dots, and a search
// box when the list is long. Colours come from context.comfort.
//
//   GmwfSelect<String>(
//     label: 'Type',
//     value: type,
//     items: [for (final t in types) GmwfSelectItem(t, t)],
//     onChanged: (v) => setState(() => type = v),
//   )

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

class GmwfSelectItem<T> {
  const GmwfSelectItem(this.value, this.label, {this.icon, this.count, this.color, this.subtitle});

  final T value;
  final String label;
  final IconData? icon;

  /// Shown on the right of the menu row (e.g. how many records match).
  final int? count;

  /// A small dot in front of the label (status colours).
  final Color? color;
  final String? subtitle;
}

class GmwfSelect<T> extends StatefulWidget {
  const GmwfSelect({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
    this.icon,
    this.height = 36,
    this.showLabel = true,
    this.searchAfter = 8,
    this.menuWidth = 260,
    this.enabled = true,
  });

  /// What the control filters or picks ("Type", "Batch", "Branch"). Shown on the button.
  final String label;
  final T value;
  final List<GmwfSelectItem<T>> items;
  final ValueChanged<T> onChanged;
  final IconData? icon;
  final double height;

  /// False only where the label would repeat a heading right next to it.
  final bool showLabel;

  /// A search box appears when the list has more items than this.
  final int searchAfter;
  final double menuWidth;
  final bool enabled;

  @override
  State<GmwfSelect<T>> createState() => _GmwfSelectState<T>();
}

class _GmwfSelectState<T> extends State<GmwfSelect<T>> {
  final _controller = MenuController();
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  GmwfSelectItem<T>? get _current {
    for (final i in widget.items) {
      if (i.value == widget.value) return i;
    }
    return widget.items.isEmpty ? null : widget.items.first;
  }

  void _pick(T v) {
    _controller.close();
    if (v != widget.value) widget.onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final cur = _current;
    final hasSearch = widget.items.length > widget.searchAfter;
    final q = _query.trim().toLowerCase();
    final shown = q.isEmpty
        ? widget.items
        : widget.items.where((i) => i.label.toLowerCase().contains(q) || (i.subtitle ?? '').toLowerCase().contains(q)).toList();

    return MenuAnchor(
      controller: _controller,
      onClose: () {
        if (_query.isNotEmpty) setState(() => _query = '');
        _search.clear();
      },
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(c.surface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(8),
        shadowColor: WidgetStatePropertyAll(Colors.black.withValues(alpha: 0.18)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 6)),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Gr.r3),
          side: BorderSide(color: c.border),
        )),
        maximumSize: const WidgetStatePropertyAll(Size(double.infinity, 440)),
      ),
      menuChildren: [
        SizedBox(
          width: widget.menuWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
                child: Text(widget.label.toUpperCase(), style: GText.overline(c.textMuted)),
              ),
              if (hasSearch)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                  child: TextField(
                    controller: _search,
                    autofocus: true,
                    style: GText.body2(c.textPrimary),
                    onChanged: (v) => setState(() => _query = v),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Search ${widget.label.toLowerCase()}…',
                      prefixIcon: Icon(GIcons.search, size: 16, color: c.textMuted),
                      prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 32),
                      contentPadding: const EdgeInsets.symmetric(vertical: 8),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(Gr.r2)),
                    ),
                  ),
                ),
              if (shown.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text('Nothing matches "$_query"', style: GText.caption(c.textMuted)),
                ),
              for (final item in shown) _row(context, item),
            ],
          ),
        ),
      ],
      builder: (context, controller, _) => _button(context, cur, controller),
    );
  }

  Widget _row(BuildContext context, GmwfSelectItem<T> item) {
    final c = context.comfort;
    final selected = item.value == widget.value;
    return InkWell(
      onTap: () => _pick(item.value),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? c.brandSoft : null,
          borderRadius: BorderRadius.circular(Gr.r2),
        ),
        child: Row(children: [
          if (item.color != null) ...[
            Container(width: 8, height: 8, decoration: BoxDecoration(color: item.color, shape: BoxShape.circle)),
            const SizedBox(width: 10),
          ] else if (item.icon != null) ...[
            Icon(item.icon, size: 16, color: selected ? c.brand : c.textSecondary),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.label,
                  overflow: TextOverflow.ellipsis,
                  style: (selected ? GText.body2Bold(c.brand) : GText.body2(c.textPrimary)),
                ),
                if (item.subtitle != null && item.subtitle!.isNotEmpty)
                  Text(item.subtitle!, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
              ],
            ),
          ),
          if (item.count != null)
            Container(
              margin: const EdgeInsets.only(left: 8),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(Gr.rFull)),
              child: Text('${item.count}', style: GText.caption(c.textSecondary)),
            ),
          SizedBox(
            width: 26,
            child: selected ? Icon(GIcons.check, size: 16, color: c.brand) : null,
          ),
        ]),
      ),
    );
  }

  Widget _button(BuildContext context, GmwfSelectItem<T>? cur, MenuController controller) {
    final c = context.comfort;
    final open = controller.isOpen;
    return InkWell(
      onTap: widget.enabled ? () => open ? controller.close() : controller.open() : null,
      borderRadius: BorderRadius.circular(Gr.r3),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: widget.height,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: open ? c.brandSoft : c.surface,
          borderRadius: BorderRadius.circular(Gr.r3),
          border: Border.all(color: open ? c.brand : c.border, width: open ? 1.3 : 1),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (widget.icon != null) ...[
            Icon(widget.icon, size: 15, color: c.brand),
            const SizedBox(width: 6),
          ],
          if (widget.showLabel) Text('${widget.label}: ', style: GText.body2(c.textSecondary)),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(cur?.label ?? '—', overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
          ),
          const SizedBox(width: 4),
          AnimatedRotation(
            turns: open ? 0.5 : 0,
            duration: const Duration(milliseconds: 150),
            child: Icon(GIcons.chevronDown, size: 16, color: c.textSecondary),
          ),
        ]),
      ),
    );
  }
}
