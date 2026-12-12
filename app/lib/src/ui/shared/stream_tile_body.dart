import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:bloc_signals_flutter/bloc_signals_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:simutil_app/src/devices/device_form_factor.dart';
import 'package:simutil_app/src/di.dart';
import 'package:simutil_app/src/settings/device_settings_cubit.dart';
import 'package:simutil_app/src/stream/ios/frame_pack.dart';
import 'package:simutil_app/src/stream/ios/ios_device_session.dart';
import 'package:simutil_app/src/stream/ios/iphone_bezels.dart';
import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';
import 'package:simutil_app/src/stream/streams_state.dart';
import 'package:simutil_app/src/ui/shared/apple_device_frame.dart';
import 'package:simutil_app/src/ui/shared/device_frame.dart';
import 'package:simutil_app/src/ui/shared/pack_device_frame.dart';
import 'package:simutil_app/src/ui/shared/touch_surface.dart';
import 'package:simutil_app/src/ui/streams/duo_3d_view.dart';
import 'package:simutil_app/src/ui/streams/duo_hinge_bar.dart';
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
    final frameColor = context.select<DeviceSettingsCubit, String?>(
      (c) => c.of(entry.device).frameColor,
    );
    return LayoutBuilder(
      builder: (context, box) => switch (entry.status) {
        SessionLive(:final width, :final height, :final inputBlocked)
            when session != null =>
          _live(
            session,
            width,
            height,
            inputBlocked,
            // A tile too narrow for the hinge bar leaves it out.
            hingeBar: box.maxWidth >= DuoHingeBar.minWidth,
            frameColor: frameColor,
          ),
        final status => placeholder(status),
      },
    );
  }

  Widget _live(
    DeviceSession session,
    int width,
    int height,
    bool inputBlocked, {
    required bool hingeBar,
    String? frameColor,
  }) {
    final duo = session is IosSimSession && session.isDuo;
    final bar = duo && hingeBar;
    // An iPhone Duo's frame is the device itself, in 3D.
    if (duo && showFrame) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            // The render's own margin already spaces the hinge bar.
            padding: EdgeInsets.only(
              left: 8,
              top: 8,
              right: 8,
              bottom: bar ? 0 : 8,
            ),
            child: _Duo3DBox(
              session: session,
              // The open device face on, as the native camera frames it.
              // One shape at every angle: the lit screen flips back and
              // forth while folding, and resizing then would jump.
              aspect: 17 / 12.2,
              maxHeight: max(
                0,
                this.maxVideoHeight - (bar ? DuoHingeBar.height : 0),
              ),
            ),
          ),
          if (bar) DuoHingeBar(session: session),
        ],
      );
    }
    // Leave room for the banner and hinge bar so the video still fits.
    final maxVideoHeight = max(
      0.0,
      this.maxVideoHeight -
          (inputBlocked ? 56 : 0) -
          (bar ? DuoHingeBar.height : 0),
    );
    final screen = Size(width.toDouble(), height.toDouble());
    final pack = session is IosSimSession && showFrame
        ? getIt<FramePack>()
        : null;
    final packFrame = pack?.match(
      width: width,
      height: height,
      deviceName: entry.device.name,
    );
    Widget frame(double maxHeight) => switch (session) {
      _ when pack != null && packFrame != null => PackDeviceFrame(
        pack: pack,
        frame: packFrame,
        color: frameColor,
        maxHeight: maxHeight,
        child: TouchSurface(session: session),
      ),
      IosSimSession(:final chrome?) || IosDeviceSession(:final chrome?)
          when showFrame && _fits(chrome.screen, screen) =>
        AppleDeviceFrame(
          chrome: chrome,
          maxHeight: maxHeight,
          onButton: session.press,
          bezel: session is IosSimSession
              ? getIt<IphoneBezels>().match(entry.device.name)?.fitting(screen)
              : null,
          bezelColor: frameColor,
          child: TouchSurface(session: session),
        ),
      _ => DeviceFrame(
        formFactor: DeviceFormFactor.of(entry.device),
        screenSize: screen,
        maxHeight: maxHeight,
        enabled: showFrame,
        onButton: session.press,
        child: TouchSurface(session: session),
      ),
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (inputBlocked) banner(session),
        Padding(
          padding: const EdgeInsets.all(8),
          // A Duo's stream comes upright; only its 3D view turns.
          child: session is IosSimSession && !duo
              ? _Upright(
                  turns: session.quarterTurns,
                  maxHeight: maxVideoHeight,
                  frame: frame,
                )
              : frame(maxVideoHeight),
        ),
        if (bar) DuoHingeBar(session: session),
      ],
    );
  }

  /// Whether a frame's [frame] screen has the [video]'s shape.
  static bool _fits(Size frame, Size video) =>
      (frame.aspectRatio - video.aspectRatio).abs() < 0.02;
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

/// The iPhone Duo 3D view in a box of the device's shape, fitting the
/// width and [maxHeight] as the 2D frame does, centred in a box of fixed
/// height, turned by the session's quarter turns as [_Upright] turns the
/// 2D frame. Touches land in the unturned view, so the native hit test
/// needs no mapping.
class _Duo3DBox extends StatelessWidget {
  const _Duo3DBox({
    required this.session,
    required this.aspect,
    required this.maxHeight,
  });

  final IosSimSession session;
  final double aspect;
  final double maxHeight;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => ValueListenableBuilder(
      valueListenable: session.quarterTurns,
      builder: (context, turns, _) {
        // Sideways, the device's width spans the height.
        final shown = turns.isOdd ? 1 / aspect : aspect;
        final height = min(maxHeight, box.maxWidth / shown);
        // One box for either turn (the sideways one is the taller), so
        // turning does not move the hinge bar under it.
        return SizedBox(
          height: min(maxHeight, box.maxWidth * max(aspect, 1 / aspect)),
          child: Center(
            child: SizedBox(
              width: height * shown,
              height: height,
              child: RotatedBox(
                quarterTurns: turns,
                child: Duo3DView(session: session),
              ),
            ),
          ),
        );
      },
    ),
  );
}
