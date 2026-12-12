import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:simutil_core/simutil_core.dart';

/// An iPhone bezel image body for one simulator: its colours and where the
/// screen sits in the image.
final class IphoneBezel {
  const IphoneBezel({
    required this.body,
    required this.colors,
    required this.size,
    required this.screen,
    this.buttons = const {},
  });

  /// `iPhone 17 Pro Portrait`.
  final String body;

  /// Colour names, empty when the body has a single image.
  final List<String> colors;

  /// The image's size and the screen hole in it, in pixels.
  final Size size;
  final Rect screen;

  /// Side buttons painted on the image, as fractions of its size.
  final Map<DeviceButton, Rect> buttons;

  /// This bezel when a [video] of that shape fits its screen hole, else
  /// null.
  IphoneBezel? fitting(Size video) =>
      (screen.size.aspectRatio - video.aspectRatio).abs() < 0.02 ? this : null;

  /// The colour shown for [color]: itself when the body has it, else a
  /// dark one, which reads as no colour in particular.
  String? colorFor(String? color) {
    if (colors.isEmpty || colors.contains(color)) return color;
    return colors.firstWhere(
      (c) => c.contains('Black') || c.contains('Midnight'),
      orElse: () => colors.first,
    );
  }

  /// The image asset of this body in [color] (see [colorFor]).
  String imagePath(String? color) {
    final c = colorFor(color);
    return '${IphoneBezels.dir}/$body${c == null ? '' : ' $c'}.webp';
  }
}

/// iPhone bezel images bundled with the app (`assets/bezels`): one per
/// body and colour, portrait only. `bezels.json` gives each image's `size`
/// and `screen` hole in pixels, and its side `buttons` as fractions of the
/// image (found by `tool/bezel_buttons.py`).
final class IphoneBezels {
  IphoneBezels.parse(Object? json) {
    if (json is! Map) return;
    for (final MapEntry(:key, :value) in json.entries) {
      if ((key, value) case (
        final String name,
        {'size': [num w, num h], 'screen': [num x, num y, num sw, num sh]},
      )) {
        _art[name] = (
          size: Size(w.toDouble(), h.toDouble()),
          screen: Rect.fromLTWH(
            x.toDouble(),
            y.toDouble(),
            sw.toDouble(),
            sh.toDouble(),
          ),
          buttons: {
            if (value['buttons'] case final Map buttons)
              for (final MapEntry(:key, :value) in buttons.entries)
                if ((_buttons[key], value) case (
                  final button?,
                  [num bx, num by, num bw, num bh],
                ))
                  button: Rect.fromLTWH(
                    bx.toDouble(),
                    by.toDouble(),
                    bw.toDouble(),
                    bh.toDouble(),
                  ),
          },
        );
      }
    }
  }

  static const _buttons = {
    'volume-up': DeviceButton.volumeUp,
    'volume-down': DeviceButton.volumeDown,
    'power': DeviceButton.lock,
  };

  static const dir = 'assets/bezels';

  static Future<IphoneBezels> loadBundled(AssetBundle bundle) async =>
      IphoneBezels.parse(
        jsonDecode(await bundle.loadString('$dir/bezels.json')),
      );

  final _art =
      <String, ({Size size, Rect screen, Map<DeviceButton, Rect> buttons})>{};

  /// The bezel of simulator [deviceName] (`iPhone 17 Pro`), null for one
  /// without art (16e, 17e, the Duo's 3D view).
  IphoneBezel? match(String deviceName) => _named(_body(deviceName));

  IphoneBezel? _named(String body) {
    final names = [
      for (final name in _art.keys)
        if (name == body || name.startsWith('$body ')) name,
    ]..sort();
    if (names.isEmpty) return null;
    final art = _art[names.first]!;
    return IphoneBezel(
      body: body,
      colors: [
        for (final name in names)
          if (name != body) name.substring(body.length + 1),
      ],
      size: art.size,
      screen: art.screen,
      buttons: art.buttons,
    );
  }

  /// The image body of a simulator name: `iPhone 17 Pro` is `iPhone 17 Pro
  /// Portrait`; models sharing a front share a body.
  static String _body(String deviceName) {
    final name = deviceName.trim();
    if (name.startsWith('iPhone SE (2nd') ||
        name.startsWith('iPhone SE (3rd') ||
        name == 'iPhone 8') {
      return 'iPhone 8 and 2020 SE';
    }
    if (RegExp(r'^iPhone 1[23]( mini| Pro Max| Pro)?$').firstMatch(name)
        case final m?) {
      return 'iPhone 12-13${switch (m[1]) {
        ' mini' => ' mini',
        ' Pro Max' => ' Pro Max',
        _ => ' Pro',
      }} Portrait';
    }
    return switch (name) {
      'iPhone X' || 'iPhone Xs' || 'iPhone XS' => 'iPhone 11 Pro Portrait',
      'iPhone Xs Max' || 'iPhone XS Max' => 'iPhone 11 Pro Max Portrait',
      'iPhone XR' => 'iPhone 11 Portrait',
      _ => '$name Portrait',
    };
  }
}
