import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

/// A bounded, lazy strip; never builds or renders every recent PDF at once.
class RecentHorizontalPreview extends StatelessWidget {
  const RecentHorizontalPreview({
    super.key, required this.itemCount, required this.itemBuilder,
    required this.emptyLabel,
  });
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final String emptyLabel;
  static const double cardWidth = 118;
  static const double thumbnailHeight = 118;

  @override
  Widget build(BuildContext context) {
    if (itemCount == 0) {
      return SizedBox(height: 90, child: Center(child: Text(emptyLabel)));
    }
    // Allow larger accessibility text without overflowing the metadata area.
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final height = thumbnailHeight + 88 * scale.clamp(1.0, 3.0);
    return SizedBox(
      height: height,
      child: ListView.separated(
        key: const ValueKey('recent-horizontal-strip'),
        scrollDirection: Axis.horizontal,
        primary: false,
        scrollCacheExtent: const ScrollCacheExtent.pixels(0),
        itemCount: itemCount,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) => SizedBox(
          width: cardWidth,
          child: itemBuilder(context, index),
        ),
      ),
    );
  }
}

class RecentPreviewCard extends StatelessWidget {
  const RecentPreviewCard({
    super.key, required this.thumbnail, required this.name,
    required this.activity, this.onOpen, this.onHold,
    this.actions,
  });
  final Widget thumbnail;
  final String name, activity;
  final VoidCallback? onOpen, onHold;
  final Widget? actions;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    elevation: 0,
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onOpen,
      onLongPress: onHold,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: RecentHorizontalPreview.thumbnailHeight,
            child: Stack(
              fit: StackFit.expand,
              children: [
                thumbnail,
                if (actions != null)
                  Positioned(
                    top: 2, right: 2,
                    child: Material(
                      color: Theme.of(context).colorScheme.surface,
                      shape: const CircleBorder(),
                      child: actions!,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(child: Padding(
            padding: const EdgeInsets.fromLTRB(7, 6, 7, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(activity, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          )),
        ],
      ),
    ),
  );
}
