import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:simutil_app/src/di.dart';
import 'package:simutil_app/src/ui/design/design.dart';
import 'package:simutil_app/src/ui/recording_toast.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_harmony/simutil_harmony.dart';

/// Shows a still of [device]'s screen in a dialog.
///
/// This is the desktop app's HarmonyOS preview until streaming lands in the
/// next phase; the image is a one-off hdc screenshot, not a live feed.
Future<void> showHarmonyScreenshotPreview(
  BuildContext context,
  Device device,
) async {
  try {
    final bytes = await getIt<HarmonyDeviceService>().screenshot(device.id);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) =>
          _ScreenshotDialog(device: device, bytes: Uint8List.fromList(bytes)),
    );
  } catch (e) {
    if (!context.mounted) return;
    showNotice(
      context,
      'Screenshot failed',
      subtitle: '$e',
      tone: NoticeTone.error,
    );
  }
}

class _ScreenshotDialog extends StatelessWidget {
  const _ScreenshotDialog({required this.device, required this.bytes});

  final Device device;
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    final t = SimuTokens.of(context);
    return Dialog(
      backgroundColor: t.panel,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 720),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
              child: Row(
                children: [
                  Expanded(child: Text(device.name, style: t.title)),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Image.memory(bytes, fit: BoxFit.contain),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
