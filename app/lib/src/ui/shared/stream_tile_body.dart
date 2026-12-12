import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:simutil_app/src/devices/device_form_factor.dart';
import 'package:simutil_app/src/stream/ios/ios_device_session.dart';
import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';
import 'package:simutil_app/src/stream/streams_state.dart';
import 'package:simutil_app/src/ui/shared/apple_device_frame.dart';
import 'package:simutil_app/src/ui/shared/device_frame.dart';
import 'package:simutil_app/src/ui/shared/touch_surface.dart';
import 'package:simutil_core/simutil_core.dart';

/// The live screen of a tile, framed or bare; [placeholder] covers the
/// connecting and failed states and [banner] warns about blocked input.
class StreamTileBody extends StatelessWidget {
  const StreamTileBody({
    super.key,
    required this.entry,
    required this.session,
    required this.maxVideoHeight,
    required this.showFrame,
    required this.placeholder,
    required this.banner,
  });

  final StreamEntry entry;
  final DeviceSession? session;
  final double maxVideoHeight;
  final bool showFrame;
  final Widget Function(SessionStatus status) placeholder;
  final Widget Function(DeviceSession session) banner;

  @override
  Widget build(BuildContext context) {
    final session = this.session;
    return switch (entry.status) {
      SessionLive(:final width, :final height, :final inputBlocked)
          when session != null =>
        _live(session, width, height, inputBlocked),
      final status => placeholder(status),
    };
  }

  Widget _live(
    DeviceSession session,
    int width,
    int height,
    bool inputBlocked,
  ) {
    // Leave room for the banner so the video still fits.
    final maxVideoHeight = max(
      0.0,
      inputBlocked ? this.maxVideoHeight - 56 : this.maxVideoHeight,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (inputBlocked) banner(session),
        Padding(
          padding: const EdgeInsets.all(8),
          child: session is IosSimSession
              ? _Upright(
                  turns: session.quarterTurns,
                  maxHeight: maxVideoHeight,
                  frame: (maxHeight) =>
                      _frame(session, width, height, maxHeight),
                )
              : _frame(session, width, height, maxVideoHeight),
        ),
      ],
    );
  }

  Widget _frame(
    DeviceSession session,
    int width,
    int height,
    double maxHeight,
  ) => switch (session) {
    IosSimSession(:final chrome?) ||
    IosDeviceSession(:final chrome?) when showFrame => AppleDeviceFrame(
      chrome: chrome,
      maxHeight: maxHeight,
      onButton: session.press,
      child: TouchSurface(session: session),
    ),
    _ => DeviceFrame(
      formFactor: DeviceFormFactor.of(entry.device),
      screenSize: Size(width.toDouble(), height.toDouble()),
      maxHeight: maxHeight,
      enabled: showFrame,
      onButton: session.press,
      child: TouchSurface(session: session),
    ),
  };
}

/// A simulator's portrait [frame] turned by [turns] quarter turns, so a
/// landscape app shows upright, scaled down to fit [maxHeight] and the
/// width. Touches land in the unturned (framebuffer) space, so input needs
/// no mapping.
class _Upright extends StatelessWidget {
  const _Upright({
    required this.turns,
    required this.maxHeight,
    required this.frame,
  });

  final ValueListenable<int> turns;
  final double maxHeight;
  final Widget Function(double maxHeight) frame;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => ValueListenableBuilder(
      valueListenable: turns,
      builder: (context, turns, _) => ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: box.maxWidth,
          maxHeight: maxHeight,
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: RotatedBox(
            quarterTurns: turns,
            // Sideways, the frame's height spans the width.
            child: frame(
              turns.isOdd && box.hasBoundedWidth ? box.maxWidth : maxHeight,
            ),
          ),
        ),
      ),
    ),
  );
}
