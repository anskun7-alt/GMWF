// The one phone bottom bar (user, 2026-12-09: "follow the teacher's design").
// Madrassa teachers, and dashboard users with few screens (Supervisor…), use it.
//
// Flat theme surface, a soft brand pill behind the selected icon, a label under
// every icon. All items fit the width when they can; otherwise the bar scrolls
// sideways and keeps the selected item in the middle.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

class GmwfPhoneBottomBar extends StatefulWidget {
  const GmwfPhoneBottomBar({
    super.key,
    required this.selectedIndex,
    required this.onTabSelected,
    required this.titles,
    required this.icons,
    required this.activeIcons,
    this.badges,
    this.labelStyle,
  });

  /// -1 = nothing on the bar is selected (e.g. a page opened from the menu).
  final int selectedIndex;
  final ValueChanged<int> onTabSelected;
  final List<String> titles;
  final List<IconData> icons;
  final List<IconData> activeIcons;

  /// A red count on an item (0 / null = none). Same length as [titles] when given.
  final List<int>? badges;

  /// Lets a screen use its own label font (Urdu Nastaliq on madrassa screens).
  final TextStyle Function(TextStyle base)? labelStyle;

  @override
  State<GmwfPhoneBottomBar> createState() => _GmwfPhoneBottomBarState();
}

class _GmwfPhoneBottomBarState extends State<GmwfPhoneBottomBar> {
  late final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToSelected(animate: false));
  }

  @override
  void didUpdateWidget(covariant GmwfPhoneBottomBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToSelected(animate: true));
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToSelected({bool animate = true}) {
    if (!mounted || !_scroll.hasClients || widget.selectedIndex < 0) return;
    const itemWidth = 72.0;
    final screenWidth = MediaQuery.of(context).size.width;
    final target = (widget.selectedIndex * itemWidth) - (screenWidth / 2) + (itemWidth / 2);
    final offset = target.clamp(0.0, _scroll.position.maxScrollExtent);
    if (animate) {
      _scroll.animateTo(offset, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic);
    } else {
      _scroll.jumpTo(offset);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border))),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 62,
          child: LayoutBuilder(builder: (context, constraints) {
            final total = widget.titles.length;
            // Six items still fit a 360 px phone without scrolling.
            final fitsAll = constraints.maxWidth >= total * 58.0;
            final itemWidth = fitsAll ? constraints.maxWidth / total : 72.0;
            return ListView.builder(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              physics: fitsAll ? const NeverScrollableScrollPhysics() : const BouncingScrollPhysics(),
              itemCount: total,
              itemBuilder: (context, i) {
                final on = widget.selectedIndex == i;
                final badge = widget.badges != null && i < widget.badges!.length ? widget.badges![i] : 0;
                Widget icon = Icon(on ? widget.activeIcons[i] : widget.icons[i], size: 20, color: on ? c.brand : c.textMuted);
                if (badge > 0) {
                  icon = Badge(label: Text(badge > 99 ? '99+' : '$badge'), backgroundColor: c.danger, child: icon);
                }
                final base = TextStyle(
                  color: on ? c.brand : c.textMuted,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 11,
                );
                return Semantics(
                  selected: on,
                  button: true,
                  child: InkWell(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      widget.onTabSelected(i);
                    },
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      width: itemWidth,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          curve: Curves.easeOutCubic,
                          height: 30,
                          width: 56,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: on ? c.brandSoft : Colors.transparent,
                            borderRadius: BorderRadius.circular(15),
                          ),
                          child: icon,
                        ),
                        const SizedBox(height: 3),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Text(
                            widget.titles[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: widget.labelStyle?.call(base) ?? base,
                          ),
                        ),
                      ]),
                    ),
                  ),
                );
              },
            );
          }),
        ),
      ),
    );
  }
}
