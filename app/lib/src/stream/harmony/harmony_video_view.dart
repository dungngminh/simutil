import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_h264/simutil_h264.dart';
import 'package:simutil_harmony/simutil_harmony.dart';

import 'package:simutil_app/src/stream/stream_fps.dart';

/// Shows a [HarmonyEmulatorSession]'s shared-memory frames on a texture.
///
/// The emulator publishes RGBA frames; the session scales and converts each
/// new frame into the RGB888 shared file this view maps through
/// `SharedFrameTexture`, the same path Android emulators use.
class HarmonyEmulatorVideoView extends StatefulWidget {
  /// Shows [session]'s screen.
  const HarmonyEmulatorVideoView({super.key, required this.session});

  /// The session whose screen is shown.
  final HarmonyEmulatorSession session;

  @override
  State<HarmonyEmulatorVideoView> createState() =>
      _HarmonyEmulatorVideoViewState();
}

class _HarmonyEmulatorVideoViewState extends State<HarmonyEmulatorVideoView> {
  SharedFrameTexture? _texture;
  StreamSubscription<HarmonyFrame>? _frames;
  Timer? _resize;
  bool _disposed = false;

  (int, int)? _requested;
  (int, int)? _wanted;

  static const _settle = Duration(milliseconds: 150);

  void _want(Size size, double pixelRatio) {
    final live = widget.session.status;
    if (live is! SessionLive || size.isEmpty) return;
    final wanted = (
      min((size.width * pixelRatio).round(), live.width),
      min((size.height * pixelRatio).round(), live.height),
    );
    if (wanted == _wanted) return;
    _wanted = wanted;
    _resize?.cancel();
    _resize = Timer(_requested == null ? Duration.zero : _settle, _request);
  }

  Future<void> _request() async {
    final wanted = _wanted;
    if (wanted == null || wanted == _requested || _disposed) return;
    _requested = wanted;
    final (width, height) = wanted;
    await _frames?.cancel();
    _frames = null;
    final capacity = width * height * 3;
    var texture = _texture;
    try {
      if (texture == null) {
        texture = await SharedFrameTexture.create(capacity);
        if (_disposed) return unawaited(texture.dispose());
        setFrameCounter(widget.session, texture.framesShown);
        setState(() => _texture = texture);
      } else {
        await texture.resize(capacity);
      }
    } catch (_) {
      _requested = null;
      return;
    }
    if (_disposed || _requested != wanted) return;
    _frames = widget.session
        .frames(path: texture.path, width: width, height: height)
        .listen(
          (frame) => texture!.present(frame.width, frame.height),
          onError: (Object _) {},
        );
  }

  @override
  void dispose() {
    _disposed = true;
    _resize?.cancel();
    unawaited(_frames?.cancel());
    if (_texture case final texture?) {
      removeFrameCounter(widget.session, texture.framesShown);
      unawaited(texture.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        _want(constraints.biggest, pixelRatio);
        return switch (_texture) {
          final texture? => Texture(
            textureId: texture.textureId,
            filterQuality: FilterQuality.low,
          ),
          null => const ColoredBox(color: Color(0xFF000000)),
        };
      },
    );
  }
}

/// Shows a [HarmonyDeviceSession]'s JPEG screenshots.
///
/// Physical HarmonyOS devices are polled through `snapshot_display`, so this
/// is a preview (a few frames per second) rendered as decoded images rather
/// than a native video texture.
class HarmonyDeviceVideoView extends StatefulWidget {
  /// Shows [session]'s screen.
  const HarmonyDeviceVideoView({super.key, required this.session});

  /// The session whose screen is shown.
  final HarmonyDeviceSession session;

  @override
  State<HarmonyDeviceVideoView> createState() => _HarmonyDeviceVideoViewState();
}

class _HarmonyDeviceVideoViewState extends State<HarmonyDeviceVideoView> {
  StreamSubscription<Uint8List>? _video;
  ui.Image? _image;
  bool _decoding = false;
  Uint8List? _pending;
  int _shown = 0;
  bool _disposed = false;
  Future<int> _counter() async => _shown;

  @override
  void initState() {
    super.initState();
    setFrameCounter(widget.session, _counter);
    _video = widget.session.video.listen(_receive);
  }

  void _receive(Uint8List bytes) {
    if (_decoding) {
      // Decoding is slower than capture; keep only the newest frame.
      _pending = bytes;
      return;
    }
    unawaited(_decode(bytes));
  }

  Future<void> _decode(Uint8List bytes) async {
    _decoding = true;
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (_disposed) {
        frame.image.dispose();
        return;
      }
      final previous = _image;
      setState(() {
        _image = frame.image;
        _shown += 1;
      });
      previous?.dispose();
    } catch (_) {
      // A torn JPEG is skipped; the next capture replaces it.
    } finally {
      _decoding = false;
      final pending = _pending;
      _pending = null;
      if (pending != null && !_disposed) unawaited(_decode(pending));
    }
  }

  @override
  void dispose() {
    _disposed = true;
    removeFrameCounter(widget.session, _counter);
    unawaited(_video?.cancel());
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (_image) {
    final image? => RawImage(
      image: image,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.low,
    ),
    null => const ColoredBox(color: Color(0xFF000000)),
  };
}
