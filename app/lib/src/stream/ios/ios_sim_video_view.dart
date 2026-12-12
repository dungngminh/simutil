import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';

import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';

/// Shows an [IosSimSession]'s texture and asks for frames the size it takes
/// on screen, so a grid tile does not hold full-resolution frames.
class IosSimVideoView extends StatefulWidget {
  /// Shows [session]'s screen.
  const IosSimVideoView({
    super.key,
    required this.session,
    required this.textureId,
  });

  /// The session whose screen is shown.
  final IosSimSession session;

  /// [session]'s texture.
  final int textureId;

  @override
  State<IosSimVideoView> createState() => _IosSimVideoViewState();
}

class _IosSimVideoViewState extends State<IosSimVideoView> {
  Timer? _resize;
  (int, int)? _sent;

  /// Layout changes (window resize, rotation) settle before a new size.
  static const _settle = Duration(milliseconds: 150);

  /// Measures after layout: a FittedBox above scales the view without
  /// changing its constraints, so only the painted size tells.
  void _measure(Duration _) {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || box.size.isEmpty) return;
    final m = box.getTransformTo(null).storage;
    // Scale along x, whatever the rotation.
    final scale = sqrt(m[0] * m[0] + m[1] * m[1]);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final wanted = (
      (box.size.width * scale * ratio).ceil(),
      (box.size.height * scale * ratio).ceil(),
    );
    if (wanted == _sent) return;
    _resize?.cancel();
    _resize = Timer(_sent == null ? Duration.zero : _settle, () {
      _sent = wanted;
      widget.session.setViewSize(wanted.$1, wanted.$2);
    });
  }

  @override
  void dispose() {
    _resize?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Rebuilds, and so measures again, when the window or display changes.
    MediaQuery.devicePixelRatioOf(context);
    MediaQuery.sizeOf(context);
    WidgetsBinding.instance.addPostFrameCallback(_measure);
    return Texture(
      textureId: widget.textureId,
      filterQuality: FilterQuality.low,
    );
  }
}
