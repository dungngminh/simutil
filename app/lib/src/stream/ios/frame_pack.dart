import 'dart:convert';

import 'package:flutter/services.dart';

/// A device frame image set from a frame pack: `NewFrames.json` plus
/// `<name> <colour>.webp` (or `<name>.webp`) and `<name>_mask.webp` files.
final class PackFrame {
  const PackFrame({
    required this.name,
    required this.screen,
    required this.colors,
    required this.hasMask,
  });

  final String name;

  /// The screen opening in the frame image, in pixels.
  final Rect screen;

  /// Colour names, empty when the frame has a single `<name>.webp`.
  final List<String> colors;

  /// Whether `<name>_mask.webp` shapes the screen (white shows, black hides).
  final bool hasMask;
}

/// The frames of a frame pack that simutil uses: Apple Watch, which Xcode
/// has no Simulator frame for.
final class FramePack {
  FramePack._(this.dir, this._entries, this._variants, this._files);

  /// Folder of the pack bundled with the app (Watch frames only).
  static const bundledDir = 'assets/frames';

  /// Reads the bundled pack's `NewFrames.json` and file list from [bundle].
  static Future<FramePack> loadBundled(AssetBundle bundle) async {
    final assets = (await AssetManifest.loadFromAssetBundle(
      bundle,
    )).listAssets();
    return parse(
      bundledDir,
      jsonDecode(await bundle.loadString('$bundledDir/NewFrames.json')),
      [
        for (final a in assets)
          if (a.startsWith('$bundledDir/')) a.substring(bundledDir.length + 1),
      ],
    );
  }

  /// [json] is `NewFrames.json`: frames keyed by screen pixel width, with
  /// `overlap/<height>` when several screens share a width, and named
  /// `variants` of the same screens.
  static FramePack parse(String dir, Object? json, List<String> files) {
    final entries = <(int, int?), Map<String, Object?>>{};
    final variants = <String, Map<String, Object?>>{};
    if (json is Map) {
      for (final MapEntry(:key, :value) in json.entries) {
        if (value is! Map) continue;
        if (key == 'variants') {
          for (final v in value.values) {
            if (v case {'name': final String name}) variants[name] = v.cast();
          }
          continue;
        }
        final width = int.tryParse('$key');
        if (width == null) continue;
        if (value['name'] is String) entries[(width, null)] = value.cast();
        if (value['overlap'] case final Map overlap) {
          for (final MapEntry(key: h, value: v) in overlap.entries) {
            final height = int.tryParse('$h');
            if (height != null && v is Map) entries[(width, height)] = v.cast();
          }
        }
      }
    }
    return FramePack._(dir, entries, variants, files);
  }

  final String dir;
  final Map<(int, int?), Map<String, Object?>> _entries;
  final Map<String, Map<String, Object?>> _variants;
  final List<String> _files;

  /// The frame for a [width] x [height] pixel screen of simulator
  /// [deviceName] (`Apple Watch Series 10 (46mm)`): a variant named after
  /// the model wins over the frame its screen size maps to.
  PackFrame? match({
    required int width,
    required int height,
    required String deviceName,
  }) {
    final entry = _entries[(width, height)] ?? _entries[(width, null)];
    if (entry == null) return null;
    final variant = _variants[_modelName(deviceName)];
    final spec = variant ?? entry;
    final name = spec['name'];
    if (name is! String || !name.startsWith('Watch ')) return null;
    double px(String key, num fallback) =>
        double.tryParse('${spec[key] ?? entry[key] ?? ''}') ??
        fallback.toDouble();
    final colors = [
      for (final f in _files)
        if (f.startsWith('$name ') && f.endsWith('.webp'))
          f.substring(name.length + 1, f.length - '.webp'.length),
    ]..sort();
    if (colors.isEmpty && !_files.contains('$name.webp')) return null;
    return PackFrame(
      name: name,
      screen: Rect.fromLTWH(
        px('x', 0),
        px('y', 0),
        px('resizeWidth', width),
        px('resizeHeight', height),
      ),
      colors: colors,
      hasMask: spec['mask'] == 'yes' && _files.contains('${name}_mask.webp'),
    );
  }

  /// The frame image of [frame] in [color] (its first colour when null or
  /// unknown).
  String imagePath(PackFrame frame, [String? color]) {
    if (frame.colors.isEmpty) return '$dir/${frame.name}.webp';
    final c = frame.colors.contains(color) ? color : frame.colors.first;
    return '$dir/${frame.name} $c.webp';
  }

  String maskPath(PackFrame frame) => '$dir/${frame.name}_mask.webp';

  /// `Apple Watch Series 10 (46mm)` -> `Watch Series 10 46`, the way the
  /// pack names its frames.
  static String _modelName(String deviceName) => deviceName
      .replaceFirst('Apple ', '')
      .replaceAll(RegExp(r'[()]|mm'), '')
      .trim();
}
