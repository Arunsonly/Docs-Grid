import 'package:flutter/material.dart';

/// A preview has its own open target in selection mode. The surrounding row
/// remains the selection target. Keep the thumbnail subtree mounted when the
/// checkbox appears/disappears so selection never restarts thumbnail I/O.
class SelectionPdfPreview extends StatelessWidget {
  const SelectionPdfPreview({super.key, required this.thumbnail,
    required this.selecting, required this.onOpen, this.checkbox,
    this.openEnabled = true});
  final Widget thumbnail;
  final bool selecting;
  final VoidCallback onOpen;
  final Widget? checkbox;
  final bool openEnabled;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (checkbox != null || selecting)
        if (selecting && checkbox != null) checkbox! else const SizedBox.shrink()
      else
        const SizedBox.shrink(),
      // Keep the same child position and widget tree in both modes.
      Stack(
        key: const ValueKey('pdf-preview-content'),
        alignment: Alignment.bottomRight,
        children: [
          thumbnail,
          if (selecting)
            Positioned(
              right: 0, bottom: 0,
              child: IgnorePointer(child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.92),
                  borderRadius: const BorderRadius.only(topLeft: Radius.circular(5),
                    bottomRight: Radius.circular(7)),
                ),
                child: const Padding(padding: EdgeInsets.all(2),
                  child: Icon(Icons.open_in_full, size: 15)),
              )),
            ),
          // An independent hit target, above the preview and its placeholder.
          Positioned.fill(child: Semantics(
            button: selecting,
            label: selecting ? 'Open PDF preview' : null,
            child: Tooltip(
              message: selecting ? 'Open PDF' : '',
              child: InkWell(
                key: const ValueKey('open-pdf-preview'),
                borderRadius: BorderRadius.circular(8),
                onTap: selecting && openEnabled ? onOpen : null,
              ),
            ),
          )),
        ],
      ),
    ],
  );
}
