import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';
import 'package:simutil_app/src/ui/design/design.dart';
import 'package:simutil_core/simutil_core.dart';

/// An iPhone Duo drawn in 3D by the native renderer, from a fixed view that
/// follows the hinge. A press on a screen touches it.
class Duo3DView extends StatefulWidget {
  const Duo3DView({super.key, required this.session});

  final IosSimSession session;

  @override
  State<Duo3DView> createState() => _Duo3DViewState();
}

enum _Drag { none, pending, touch }

class _Duo3DViewState extends State<Duo3DView> {
  int? _textureId;
  String? _error;
  Size _pixels = Size.zero;
  Size _size = Size.zero;
  var _drag = _Drag.none;

  /// An up that arrived while a down was still being hit-tested.
  Offset? _pendingUp;

  IosSimSession get _session => widget.session;

  @override
  void dispose() {
    if (_textureId != null) unawaited(_session.close3d());
    super.dispose();
  }

  void _layout(Size size, double ratio) {
    _size = size;
    final pixels = Size(
      (size.width * ratio).roundToDouble(),
      (size.height * ratio).roundToDouble(),
    );
    if (pixels == _pixels || pixels.isEmpty) return;
    final first = _pixels.isEmpty;
    _pixels = pixels;
    if (first) {
      unawaited(_open());
    } else if (_textureId != null) {
      _session.resize3d(pixels.width.toInt(), pixels.height.toInt());
    }
  }

  Future<void> _open() async {
    try {
      final id = await _session.open3d(
        _pixels.width.toInt(),
        _pixels.height.toInt(),
      );
      if (!mounted) return unawaited(_session.close3d());
      setState(() => _textureId = id);
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = e.message ?? e.code);
    }
  }

  (double, double) _norm(Offset p) => (p.dx / _size.width, p.dy / _size.height);

  Future<void> _down(PointerDownEvent e) async {
    if (e.buttons != kPrimaryButton) return;
    _drag = _Drag.pending;
    _pendingUp = null;
    final (x, y) = _norm(e.localPosition);
    final hit = await _session.touch3d(TouchPhase.down, x, y);
    _drag = hit ? _Drag.touch : _Drag.none;
    if (_pendingUp case final up?) {
      _pendingUp = null;
      if (hit) _send(TouchPhase.up, up);
      _drag = _Drag.none;
    }
  }

  void _send(TouchPhase phase, Offset p) {
    final (x, y) = _norm(p);
    unawaited(_session.touch3d(phase, x, y));
  }

  void _move(PointerMoveEvent e) {
    if (_drag == _Drag.touch) _send(TouchPhase.move, e.localPosition);
  }

  void _up(PointerUpEvent e) {
    if (_drag == _Drag.pending) {
      _pendingUp = e.localPosition;
      return;
    }
    if (_drag == _Drag.touch) _send(TouchPhase.up, e.localPosition);
    _drag = _Drag.none;
  }

  @override
  Widget build(BuildContext context) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        _layout(box.biggest, ratio);
        final id = _textureId;
        if (id == null) {
          // Nothing while the model loads (a moment); the error if it fails.
          final error = _error;
          if (error == null) return const SizedBox.shrink();
          return Center(
            child: Text(error, style: SimuTokens.of(context).caption),
          );
        }
        return Listener(
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: _up,
          child: Texture(textureId: id, filterQuality: FilterQuality.medium),
        );
      },
    );
  }
}
