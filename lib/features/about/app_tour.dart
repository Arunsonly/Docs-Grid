import 'package:flutter/material.dart';

enum TourAction { next, back, skip, interrupted }

class TourStep {
  const TourStep(this.page, this.anchor, this.title, this.description);
  final String page, anchor, title, description;
}

/// Read-only guidance. The spotlight never invokes the highlighted action.
/// Targets are keys on the real widgets, not screenshots or copied controls.
class AppTour {
  AppTour._();
  static const seenKey = 'docsgrid_app_tour_seen_v1';
  static const pendingKey = 'docsgrid_app_tour_pending_v1';

  static bool shouldOfferFirstLaunch({required bool seen, required bool pending,
      required bool restorePromptShown}) => !seen && (pending || !restorePromptShown);

  static List<TourStep> steps({required bool includeProfile}) => [
    const TourStep('home', 'tour-library', 'Welcome to DocsGrid',
        'Your library brings your important PDFs together. Phone PDFs shows files on your device; Grid PDFs shows your organised DocsGrid library.'),
    const TourStep('home', 'tour-home-search', 'Find a PDF',
        'Search by name to find documents quickly. Use the view button beside search to switch between list and grid layouts.'),
    const TourStep('home', 'tour-quick-access', 'Quick Access',
        'Pin frequently used folders and collections so you can open them directly from Home.'),
    const TourStep('home', 'tour-recent', 'Recent and Starred',
        'Reopen recently viewed PDFs, or use the menu to show starred files. Switch between Phone and Grid.'),
    const TourStep('home', 'home-organization-card', 'My Collections',
        'Browse documents grouped by categories, tags and Smart Collections. View all opens the complete collection.'),
    const TourStep('home', 'tour-recycle-bin', 'Recycle Bin',
        'Review deleted items and restore them when needed. Permanently deleting an item is a separate action.'),
    const TourStep('home', 'tour-upcoming-expiry', 'Upcoming Expiry',
        'See documents with upcoming expiry dates and stay informed about renewals.'),
    const TourStep('home', 'home-duplicate-files-card', 'Duplicate Files',
        'Review matching PDFs before deciding which copies to keep. DocsGrid does not delete them simply because they match.'),
    const TourStep('home', 'tour-phone-tab', 'Phone',
        'Browse PDFs stored on your device. The next step opens the real Phone screen.'),
    const TourStep('phone', 'tour-phone-search', 'Browse phone files',
        'Search phone folders or PDF names. A PDF’s actions menu lets you share it, view details or move it to Grid.'),
    const TourStep('phone', 'tour-grid-tab', 'Grid',
        'Keep important PDFs organised in your DocsGrid library.'),
    const TourStep('grid', 'tour-grid-create-folder', 'Create a folder',
        'Create folders and subfolders for your documents, such as insurance, property or personal records.'),
    const TourStep('grid', 'tour-grid-search', 'Search Grid',
        'Find folders or PDFs within your organised library.'),
    const TourStep('grid', 'grid-view-mode-toggle', 'List or grid view',
        'Choose how folders and documents are displayed. This does not change their contents.'),
    const TourStep('grid', 'tour-grid-add', 'Add PDF',
        'Choose important PDFs from your device. You can also share a PDF from another app to DocsGrid. Open a Grid PDF’s actions menu for Document Profile, category, tags and reminders.'),
    if (includeProfile) ...[
      const TourStep('profile', 'tour-profile-timing', 'Expiry and reminders',
          'Set an expiry date and schedule a reminder for an important document.'),
      const TourStep('profile', 'tour-profile-links', 'Linked Documents',
          'Connect related PDFs so they are easy to find together.'),
      const TourStep('profile', 'tour-profile-versions', 'Document versions',
          'Link older and newer copies of a document to keep track of its history.'),
      const TourStep('profile', 'tour-profile-notes', 'Personal Notes',
          'Add useful information about this PDF without editing the original file.'),
    ],
    const TourStep('home', 'tour-settings', 'Settings',
        'Manage your preferences, document organisation, storage and security in one place.'),
    const TourStep('settings', 'tour-settings-dark', 'Dark appearance',
        'Switch between light and dark appearance to suit your preference.'),
    const TourStep('settings', 'tour-settings-custom', 'Home Customisation',
        'Choose which optional sections appear on Home. Hiding a section does not delete your documents.'),
    const TourStep('custom', 'tour-custom-quick_access', 'Choose your Home sections',
        'Use these switches to show or hide Home sections. Your PDFs and collections remain saved even when a section is hidden.'),
    const TourStep('settings', 'tour-settings-category', 'Category & Tag',
        'Use categories and reusable tags to organise PDFs and find them more easily.'),
    const TourStep('settings', 'tour-settings-smart', 'Smart Collections',
        'Group related PDFs using rules, so matching documents appear together automatically.'),
    const TourStep('settings', 'tour-settings-reminder', 'Reminder',
        'Create and manage reminders for important dates and documents.'),
    const TourStep('settings', 'tour-settings-activity', 'Activity',
        'Review available activity records, including deletion, reminders and storage or recovery events.'),
    const TourStep('settings', 'tour-settings-storage', 'Storage Information',
        'Check storage usage and review ways to free up space.'),
    const TourStep('settings', 'tour-settings-lock', 'App Lock',
        'Protect DocsGrid using your device screen lock. You can manage this whenever you need to.'),
    const TourStep('settings', 'tour-settings-backup', 'Backup & Recovery',
        'Protect your library and recover your information if needed.'),
    const TourStep('backup', 'tour-full-backup', 'Full Backup',
        'Create a ZIP containing your Grid PDFs and library information. Export a copy outside the app for additional protection.'),
    const TourStep('backup', 'tour-database-backup', 'Database Backup',
        'Save library information, folders and supported settings without copying the PDF files themselves.'),
    const TourStep('backup', 'tour-restore-backup', 'Restore Backup',
        'Choose a saved backup to restore. Review the restore mode and confirmation carefully before applying changes.'),
    const TourStep('backup', 'tour-emergency-recovery', 'Emergency Recovery',
        'Find and recover existing DocsGrid folders and PDFs. This is useful when a regular backup is unavailable.'),
    const TourStep('settings', 'tour-about', 'You are ready to go',
        'Open About DocsGrid whenever you want to check your installed version or take this tour again.'),
  ];

  static Element? _find(BuildContext root, String anchor) {
    Element? found;
    void visit(Element element) {
      if (found != null) return;
      if (element.widget.key == ValueKey<String>(anchor)) {
        found = element;
        return;
      }
      element.visitChildren(visit);
    }
    if (root is Element) visit(root);
    return found;
  }

  static ScrollableState? _scrollable(BuildContext root) {
    ScrollableState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is ScrollableState) {
        final state = element.state as ScrollableState;
        if (state.position.hasContentDimensions) { found = state; return; }
      }
      element.visitChildren(visit);
    }
    if (root is Element) visit(root);
    return found;
  }

  /// Only called during a tour. Bounded discovery permits lazily built
  /// settings tiles to be located; hidden or unavailable features are skipped.
  static Future<Rect?> locate(BuildContext root, String anchor, {bool searchScroll = false}) async {
    for (var attempt = 0; attempt < 16 && root.mounted; attempt++) {
      final target = _find(root, anchor);
      if (target != null && target.mounted) {
        await Scrollable.ensureVisible(target, alignment: 0.42, duration: Duration.zero);
        await WidgetsBinding.instance.endOfFrame;
        if (!root.mounted || !target.mounted) return null;
        final render = target.findRenderObject();
        if (render is RenderBox && render.attached && render.hasSize && !render.size.isEmpty) {
          final rect = render.localToGlobal(Offset.zero) & render.size;
          final bounds = Offset.zero & MediaQuery.sizeOf(root);
          final visible = rect.intersect(bounds);
          if (visible.width > 0 && visible.height > 0 && visible.isFinite) {
            return visible;
          }
        }
        return null;
      }
      // The Home sections are optional and Phone may contain many entries.
      // Never scan their lists just to manufacture a highlight.
      if (searchScroll) {
        final scroll = _scrollable(root);
        if (scroll != null && scroll.mounted) {
          final pos = scroll.position;
          final next = (pos.pixels + pos.viewportDimension * 0.7)
              .clamp(pos.minScrollExtent, pos.maxScrollExtent).toDouble();
          if (attempt == 0 && pos.pixels > pos.minScrollExtent) {
            pos.jumpTo(pos.minScrollExtent);
          } else if (next != pos.pixels) {
            pos.jumpTo(next);
          }
        }
      }
      // Asynchronous real pages may still be rendering (e.g. profile).
      // No listener or polling exists outside an active tour.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (root.mounted) await WidgetsBinding.instance.endOfFrame;
    }
    return null;
  }

  static Future<TourAction> present(BuildContext context, Rect target,
      TourStep step, {required bool first, required bool last,
        required int position, required int total}) async {
    final result = await showGeneralDialog<TourAction>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.transparent,
      barrierLabel: 'App tour',
      transitionDuration: Duration.zero,
      pageBuilder: (context, _, __) => TourSpotlight(
        target: target, step: step, first: first, last: last,
        position: position, total: total,
      ),
    );
    return result ?? TourAction.interrupted;
  }
}

/// Modal, read-only spotlight within the application's existing Navigator.
/// App Lock remains outside this Navigator and therefore above this route.
class TourSpotlight extends StatefulWidget {
  const TourSpotlight({super.key, required this.target, required this.step,
    required this.first, required this.last, required this.position, required this.total});
  final Rect target;
  final TourStep step;
  final bool first, last;
  final int position, total;

  @override
  State<TourSpotlight> createState() => _TourSpotlightState();
}

class _TourSpotlightState extends State<TourSpotlight> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }
  Size? _lastSize;
  EdgeInsets? _lastInsets;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _lastSize = MediaQuery.sizeOf(context);
    _lastInsets = MediaQuery.viewInsetsOf(context);
  }
  @override
  void didChangeMetrics() {
    // Android may emit redundant metrics notifications during first launch.
    // Only actual geometry changes invalidate a real-widget spotlight.
    final view = View.of(context);
    final size = view.physicalSize / view.devicePixelRatio;
    final insets = EdgeInsets.fromViewPadding(view.viewInsets, view.devicePixelRatio);
    if (size == _lastSize && insets == _lastInsets) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(TourAction.interrupted);
      }
    });
  }
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final lowerTarget = widget.target.center.dy > MediaQuery.sizeOf(context).height * 0.53;
    return Stack(fit: StackFit.expand, children: [
      Positioned.fill(child: IgnorePointer(child: CustomPaint(
        painter: _SpotlightPainter(widget.target, scheme.primary),
      ))),
      SafeArea(child: Align(
        alignment: lowerTarget ? Alignment.topCenter : Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 460,
              maxHeight: MediaQuery.sizeOf(context).height * 0.48),
            child: Material(
              color: scheme.surface, elevation: 12,
              borderRadius: BorderRadius.circular(22),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                child: Column(mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text('APP TOUR  •  ${widget.position} OF ${widget.total}',
                      style: theme.textTheme.labelSmall?.copyWith(color: scheme.primary,
                        fontWeight: FontWeight.w700, letterSpacing: 0.6))),
                    IconButton(tooltip: 'Close tour',
                      onPressed: () => Navigator.of(context).pop(TourAction.skip),
                      icon: const Icon(Icons.close)),
                  ]),
                  LinearProgressIndicator(value: widget.position / widget.total),
                  const SizedBox(height: 14),
                  Text(widget.step.title, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Text(widget.step.description, style: theme.textTheme.bodyMedium),
                  const SizedBox(height: 16),
                  Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 4, children: [
                    TextButton(onPressed: () => Navigator.of(context).pop(TourAction.skip),
                      child: const Text('Skip tour')),
                    if (!widget.first) OutlinedButton(onPressed: () => Navigator.of(context).pop(TourAction.back),
                      child: const Text('Back')),
                    FilledButton(onPressed: () => Navigator.of(context).pop(TourAction.next),
                      child: Text(widget.last ? 'Finish' : 'Next')),
                  ]),
                ]),
              ),
            ),
          ),
        ),
      )),
    ]);
  }
}

class _SpotlightPainter extends CustomPainter {
  const _SpotlightPainter(this.target, this.accent);
  final Rect target;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final hole = RRect.fromRectAndRadius(
      target.inflate(3).intersect(Offset.zero & size), const Radius.circular(12));
    final mask = Path()..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)..addRRect(hole);
    canvas.drawPath(mask, Paint()..color = const Color(0xB9000000));
    canvas.drawRRect(hole, Paint()..color = accent..style = PaintingStyle.stroke..strokeWidth = 2.5);
  }

  @override
  bool shouldRepaint(covariant _SpotlightPainter oldDelegate) =>
      oldDelegate.target != target || oldDelegate.accent != accent;
}
