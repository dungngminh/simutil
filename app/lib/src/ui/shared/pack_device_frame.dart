import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:simutil_app/src/stream/ios/frame_pack.dart';

/// Frame packs by folder; read once per run.
final _packs = <String, FramePack?>{};

/// The frame pack in [dir], null without one.
FramePack? framePack(String? dir) =>
    dir == null ? null : _packs.putIfAbsent(dir, () => FramePack.load(dir));

/// Decoded frame image and screen mask per frame image path.
final _images = <String, Future<(ui.Image, ui.Image?)>>{};

/// Draws a frame-pack [frame] in [color] over [child], which fills the
/// screen opening (clipped by the frame's mask); fits the width and
/// [maxHeight]. Shows [child] bare until the images are decoded.
class PackDeviceFrame extends StatelessWidget {
  const PackDeviceFrame({
    super.key,
    required this.pack,
    required this.frame,
    required this.color,
    required this.maxHeight,
    required this.child,
  });

  final FramePack pack;
  final PackFrame frame;
  final String? color;
  final double maxHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final path = pack.imagePath(frame, color);
    final images = _images.putIfAbsent(
      path,
      () => _load(path, frame.hasMask ? pack.maskPath(frame) : null),
    );
    return FutureBuilder(
      future: images,
      builder: (context, snapshot) {
        final data = snapshot.data;
        if (data == null) return const SizedBox.shrink();
        final (image, mask) = data;
        final size = Size(image.width.toDouble(), image.height.toDouble());
        return LayoutBuilder(
          builder: (context, box) {
            final scale = min(
              box.maxWidth / size.width,
              maxHeight / size.height,
            );
            return SizedBox.fromSize(
              size: size * scale,
              child: FittedBox(
                child: SizedBox.fromSize(
                  size: size,
                  child: Stack(
                    children: [
                      Positioned.fromRect(
                        rect: frame.screen,
                        child: _masked(mask, child),
                      ),
                      Positioned.fill(
                        child: IgnorePointer(child: RawImage(image: image)),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _masked(ui.Image? mask, Widget child) {
    if (mask == null) return child;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (rect) => ImageShader(
        mask,
        TileMode.clamp,
        TileMode.clamp,
        Matrix4.diagonal3Values(
          rect.width / mask.width,
          rect.height / mask.height,
          1,
        ).storage,
      ),
      child: child,
    );
  }
}

Future<(ui.Image, ui.Image?)> _load(String path, String? maskPath) async {
  final image = await _decode(await File(path).readAsBytes());
  if (maskPath == null) return (image, null);
  return (image, await _alphaMask(await File(maskPath).readAsBytes()));
}

Future<ui.Image> _decode(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  return (await codec.getNextFrame()).image;
}

/// The pack's masks are opaque, white where the screen shows: move their
/// brightness into alpha for [BlendMode.dstIn].
Future<ui.Image> _alphaMask(Uint8List png) async {
  final source = await _decode(png);
  final rgba = (await source.toByteData())!.buffer.asUint8List();
  for (var i = 0; i < rgba.length; i += 4) {
    rgba[i + 3] = rgba[i];
  }
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    source.width,
    source.height,
    ui.PixelFormat.rgba8888,
    done.complete,
  );
  return done.future;
}
