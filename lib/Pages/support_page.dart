// lib/pages/support_page.dart
//
// Support & Help. Office ERP look (2026-12-02): OfficeErpPage frame, dense
// bordered groups, theme colours only (context.comfort). Behaviour unchanged.
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import '../utils/localization_helper.dart';
import '../services/auto_update_service.dart';
import 'home/home_module_host.dart';

class SupportPage extends StatefulWidget {
  const SupportPage({super.key});

  @override
  State<SupportPage> createState() => _SupportPageState();
}

class _SupportPageState extends State<SupportPage> {
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _bugController = TextEditingController();

  String _searchQuery = "";
  bool _submittingBug = false;
  final Set<int> _expandedFaqIndices = {};

  final List<Map<String, String>> _resources = [
    {
      'title': 'Manual',
      'subtitle': 'How to use',
      'icon': 'book',
      'url': 'https://www.gmwf.org/manual',
    },
    {
      'title': 'Videos',
      'subtitle': 'Tutorials',
      'icon': 'video',
      'url': 'https://www.gmwf.org/videos',
    },
    {
      'title': 'Changelog',
      'subtitle': "What's new",
      'icon': 'history',
      'url': 'https://www.gmwf.org/changelog',
    },
    {
      'title': 'Privacy',
      'subtitle': 'Data policy',
      'icon': 'privacy',
      'url': 'https://www.gmwf.org/privacy',
    },
  ];

  final List<Map<String, String>> _faqs = [
    {
      'question': 'How do I sync data manually?',
      'answer': 'Go to the Settings page, scroll down to the "Database & Sync" section, and click on the "Manual Sync (Upload)" button. This will push any pending local database updates to Firebase Firestore immediately.',
    },
    {
      'question': 'Printer not detected — what should I check?',
      'answer': '1. Ensure your thermal printer is turned on and connected via USB or local LAN.\n2. Go to Settings and verify the "Printer Mode" is set to "Thermal Receipt" and the width is correct (58mm or 80mm).\n3. Check if standard Windows printing queue drivers are active for the device.',
    },
    {
      'question': 'How do I change the receipt terminal ID?',
      'answer': 'Navigate to Settings, find the "DEVICES & PRINTERS" section, and enter your 4-digit alphanumeric code inside the "Terminal ID" field. The app remembers this code persistently on your disk.',
    },
    {
      'question': 'What does a factory wipe delete?',
      'answer': 'A factory data reset wipes all local cache data from the device, including unsynced local patient records, session credentials, and settings. Synced remote records in Firebase remain safe.',
    },
  ];

  @override
  void dispose() {
    _searchController.dispose();
    _bugController.dispose();
    super.dispose();
  }

  void _filterItems(String val) {
    setState(() {
      _searchQuery = val.toLowerCase().trim();
      _expandedFaqIndices.clear(); // Collapse all on search to avoid index mismatch
    });
  }

  Future<void> _launchURL(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  Future<void> _submitBugReport(BuildContext context) async {
    final c = context.comfort;
    final text = _bugController.text.trim();
    if (text.isEmpty) {
      AppToast.showSnackBar(context,
        SnackBar(content: const Text("Please write a description of the issue first."), backgroundColor: c.danger),
      );
      return;
    }

    setState(() => _submittingBug = true);

    try {
      // Send message to Sentry
      await Sentry.captureMessage(
        "User Bug Report: $text\nDevice: Windows Desktop\nTimestamp: ${DateTime.now().toIso8601String()}",
        level: SentryLevel.error,
      );

      if (mounted) {
        _bugController.clear();
        AppToast.fromSnackBar(
          SnackBar(
            content: const Text("✅ Bug report submitted to developer dashboard. Thank you!"),
            backgroundColor: c.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.fromSnackBar(
          SnackBar(content: Text("Failed to submit report: $e"), backgroundColor: c.danger),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _submittingBug = false);
      }
    }
  }

  IconData _getResourceIcon(String key) {
    switch (key) {
      case 'book':
        return Icons.menu_book_rounded;
      case 'video':
        return Icons.videocam_outlined;
      case 'history':
        return Icons.history_toggle_off_rounded;
      case 'privacy':
        return Icons.security_rounded;
      default:
        return Icons.help_outline_rounded;
    }
  }

  // ── Building blocks ──────────────────────────────────────────────────────

  /// A bordered group with a small title bar (same as the Users screens).
  Widget _group(String title, IconData icon, List<Widget> children, {Widget? trailing}) {
    final c = context.comfort;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp3, Gsp.sp3, Gsp.sp3),
          child: Row(children: [
            Icon(icon, size: 16, color: c.textSecondary),
            const SizedBox(width: Gsp.sp2),
            Expanded(child: Text(title, style: GText.body1Bold(c.textPrimary))),
            ?trailing,
          ]),
        ),
        Divider(height: 1, color: c.border),
        ...children,
      ]),
    );
  }

  /// One dense, tappable row with a hairline under it.
  Widget _linkRow({
    required IconData icon,
    required String title,
    required String subtitle,
    String? trailingText,
    required VoidCallback onTap,
    bool last = false,
  }) {
    final c = context.comfort;
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp2),
        decoration: BoxDecoration(border: last ? null : Border(bottom: BorderSide(color: c.border))),
        child: Row(children: [
          Icon(icon, size: 18, color: c.textSecondary),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(title, style: GText.body2Bold(c.textPrimary)),
              Text(subtitle, style: GText.caption(c.textMuted)),
            ]),
          ),
          if (trailingText != null) ...[
            Text(trailingText, style: GText.caption(c.textMuted)),
            const SizedBox(width: Gsp.sp2),
          ],
          Icon(Icons.open_in_new_rounded, color: c.textMuted, size: 16),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final hosted = HomeModuleHost.isModuleRoot(context);

    // Filter items based on search query
    final filteredResources = _resources.where((res) {
      if (_searchQuery.isEmpty) return true;
      return res['title']!.toLowerCase().contains(_searchQuery) ||
          res['subtitle']!.toLowerCase().contains(_searchQuery);
    }).toList();

    final filteredFaqs = _faqs.where((faq) {
      if (_searchQuery.isEmpty) return true;
      return faq['question']!.toLowerCase().contains(_searchQuery) ||
          faq['answer']!.toLowerCase().contains(_searchQuery);
    }).toList();

    // ── About (was the pink hero banner) ──
    final about = Container(
      padding: const EdgeInsets.all(Gsp.sp4),
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(8)),
          child: Icon(Icons.volunteer_activism_rounded, color: c.brand, size: 22),
        ),
        const SizedBox(width: Gsp.sp3),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text("About GMWF", style: GText.body1Bold(c.textPrimary)),
            const SizedBox(height: 2),
            Text(
              "Gulzar Madina Welfare Foundation — providing free medical assistance and social welfare services to those in need.",
              style: GText.body2(c.textSecondary),
            ),
            const SizedBox(height: Gsp.sp2),
            OfficeErpChip("All systems operational", color: c.success, icon: Icons.circle),
          ]),
        ),
      ]),
    );

    // ── Search ──
    final search = SizedBox(
      height: 40,
      child: TextField(
        controller: _searchController,
        onChanged: _filterItems,
        style: GText.body2(c.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          prefixIcon: const Icon(GIcons.search, size: 18),
          hintText: "Search for help — e.g. printer, sync, receipt...",
        ),
      ),
    );

    // ── Contact support ──
    final contact = _group("Contact support", Icons.support_agent_rounded, [
      _linkRow(
        icon: Icons.chat_bubble_outline_rounded,
        title: "WhatsApp support",
        subtitle: "+92 331 8525333",
        trailingText: "~ 2 hr reply",
        onTap: () => _launchURL("https://wa.me/923318525333"),
      ),
      _linkRow(
        icon: Icons.alternate_email_rounded,
        title: "Email support",
        subtitle: "gulzarmadina@gmail.com",
        trailingText: "~ 1 day reply",
        onTap: () => _launchURL("mailto:gulzarmadina@gmail.com"),
      ),
      _linkRow(
        icon: Icons.public_rounded,
        title: "Official website",
        subtitle: "gmwf.pk",
        onTap: () => _launchURL("https://gmwf.pk"),
        last: true,
      ),
    ]);

    // ── Helpful resources ──
    final resources = filteredResources.isEmpty
        ? null
        : _group("Helpful resources", Icons.menu_book_rounded, [
            for (final (i, res) in filteredResources.indexed)
              _linkRow(
                icon: _getResourceIcon(res['icon']!),
                title: res['title']!,
                subtitle: res['subtitle']!,
                onTap: () => _launchURL(res['url']!),
                last: i == filteredResources.length - 1,
              ),
          ]);

    // ── Common questions ──
    final faqs = filteredFaqs.isEmpty
        ? null
        : _group("Common questions", Icons.help_outline_rounded, [
            for (var index = 0; index < filteredFaqs.length; index++)
              Builder(builder: (context) {
                final faq = filteredFaqs[index];
                final isExpanded = _expandedFaqIndices.contains(index);
                return Container(
                  decoration: BoxDecoration(
                    border: index < filteredFaqs.length - 1 ? Border(bottom: BorderSide(color: c.border)) : null,
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    InkWell(
                      onTap: () {
                        setState(() {
                          if (isExpanded) {
                            _expandedFaqIndices.remove(index);
                          } else {
                            _expandedFaqIndices.add(index);
                          }
                        });
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: Gsp.sp3, horizontal: Gsp.sp4),
                        child: Row(children: [
                          Expanded(child: Text(faq['question']!, style: GText.body2Bold(c.textPrimary))),
                          Icon(
                            isExpanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                            color: c.textMuted,
                            size: 20,
                          ),
                        ]),
                      ),
                    ),
                    AnimatedCrossFade(
                      firstChild: const SizedBox.shrink(),
                      secondChild: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, 0, Gsp.sp4, Gsp.sp3),
                        child: Text(faq['answer']!, style: GText.body2(c.textSecondary).copyWith(height: 1.5)),
                      ),
                      crossFadeState: isExpanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                      duration: const Duration(milliseconds: 200),
                    ),
                  ]),
                );
              }),
          ]);

    // ── Empty state ──
    final empty = (filteredFaqs.isEmpty && filteredResources.isEmpty)
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: Gsp.sp4),
            child: Center(
              child: Column(children: [
                const GEmptyIllustration(
                  GEmptyIllustrationKind.search,
                  size: 120,
                  fallbackIcon: Icons.search_off_rounded,
                ),
                const SizedBox(height: Gsp.sp3),
                Text("No results found", style: GText.body1Bold(c.textPrimary)),
                const SizedBox(height: Gsp.sp1),
                Text(
                  "We couldn't find anything matching your search query.",
                  style: GText.body2(c.textMuted),
                  textAlign: TextAlign.center,
                ),
              ]),
            ),
          )
        : null;

    // ── Report a bug ──
    final bug = _group("Report a bug", Icons.bug_report_outlined, [
      Padding(
        padding: const EdgeInsets.all(Gsp.sp4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            "Describe what happened and we'll look into it. Include steps to reproduce if possible.",
            style: GText.caption(c.textMuted),
          ),
          const SizedBox(height: Gsp.sp3),
          TextField(
            controller: _bugController,
            maxLines: 4,
            style: GText.body2(c.textPrimary),
            decoration: const InputDecoration(
              isDense: true,
              hintText: "e.g. App crashed when I tapped Sync after adding a new patient...",
              prefixIcon: Icon(Icons.edit_note_rounded, size: 18),
            ),
          ),
          const SizedBox(height: Gsp.sp3),
          Row(children: [
            Expanded(
              child: Text("Attached logs will be included automatically", style: GText.caption(c.textMuted)),
            ),
            const SizedBox(width: Gsp.sp3),
            FilledButton(
              onPressed: _submittingBug ? null : () => _submitBugReport(context),
              child: _submittingBug
                  ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                  : const Text("Send report"),
            ),
          ]),
        ]),
      ),
    ]);

    final footer = Center(
      child: Text("GMWF Platform · v${AutoUpdateService.resolvedVersion}", style: GText.caption(c.textMuted)),
    );

    const gap = SizedBox(height: Gsp.sp3);

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Scaffold(
        backgroundColor: c.background,
        body: SafeArea(
          child: OfficeErpPage(
            title: context.tr('Support & Help'),
            icon: Icons.support_agent_rounded,
            breadcrumbs: const ['Settings'],
            actions: [
              if (!hosted)
                OutlinedButton.icon(
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(GIcons.back, size: 16),
                  label: const Text('Back'),
                ),
            ],
            scroll: true,
            child: LayoutBuilder(builder: (context, box) {
              final twoCols = box.maxWidth >= 900;
              final left = <Widget>[
                about,
                gap,
                contact,
                if (resources != null) ...[gap, resources],
              ];
              final right = <Widget>[
                if (faqs != null) ...[faqs, gap],
                ?empty,
                bug,
              ];
              final Widget content = twoCols
                  ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: left)),
                      const SizedBox(width: Gsp.sp4),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: right)),
                    ])
                  : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...left, gap, ...right]);
              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1200),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    search,
                    gap,
                    content,
                    const SizedBox(height: Gsp.sp5),
                    footer,
                  ]),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}
