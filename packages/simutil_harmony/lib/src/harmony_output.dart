import 'dart:convert';

import 'package:simutil_core/simutil_core.dart';

/// Parsers for the text/JSON output of `hdc` and the DevEco Emulator CLI.
///
/// Kept separate from the process code so the formats can be tested without
/// a device or the emulator installed.

/// One entry of `hdc list targets [-v]`.
class HdcTarget {
  /// Creates a target row.
  const HdcTarget({
    required this.id,
    required this.connected,
    required this.state,
    this.transport = '',
  });

  /// Connection key (`192.168.1.2:5555`, `emulator-5554`, …).
  final String id;

  /// Whether hdc reports this target as usable.
  final bool connected;

  /// Raw state column (`Connected`, `Offline`, …).
  final String state;

  /// Transport column (`TCP`, `USB`, …) when `-v` was used.
  final String transport;

  /// Whether this is a running emulator's host socket.
  bool get isLocalEmulator =>
      id.startsWith('127.0.0.1:') || id.startsWith('localhost:');

  /// Parses `hdc list targets` / `hdc list targets -v` output.
  ///
  /// Plain output has one key per line; `-v` adds transport, state and
  /// server columns separated by tabs or spaces.
  static List<HdcTarget> parse(String output) => [
    for (final line in output.split('\n')) ?_targetLine(line),
  ];

  static final _empty = RegExp(r'^\[Empty\]|^List of devices|^$');

  static HdcTarget? _targetLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || _empty.hasMatch(trimmed)) return null;
    final parts = trimmed.split(RegExp(r'\s+'));
    final id = parts.first;
    if (id.isEmpty) return null;
    final transport = parts.length > 1 ? parts[1] : '';
    final state = parts.length > 2 ? parts[2] : 'Connected';
    return HdcTarget(
      id: id,
      connected: _isConnected(state),
      state: state,
      transport: transport,
    );
  }

  static bool _isConnected(String state) {
    final value = state.toLowerCase();
    return value == 'connected' || value == 'ready' || value == 'device';
  }
}

/// Parsed `uitest dumpLayout` tree: the screen size plus labeled elements.
typedef HarmonyLayout = ({int width, int height, List<UiElement> elements});

/// Parses the JSON file written by `uitest dumpLayout`.
///
/// The root node's bounds are the screen; every visible node with an id,
/// text or description becomes a [UiElement] normalized to that screen.
/// `handle` carries the node's center in pixels for tapping.
///
/// Throws [FormatException] when [json] is not a layout tree.
HarmonyLayout parseHarmonyLayout(String json) {
  final root = _decode(json);
  if (root is! Map<String, dynamic>) {
    throw const FormatException('uitest layout is not a JSON object');
  }
  final rootAttributes = switch (root['attributes']) {
    final Map<String, dynamic> attributes => attributes,
    _ => const <String, dynamic>{},
  };
  final rootBounds = _bounds(rootAttributes);
  final width = rootBounds?.width ?? 0;
  final height = rootBounds?.height ?? 0;
  if (width <= 0 || height <= 0) {
    throw const FormatException('uitest layout has no root bounds');
  }
  final elements = <UiElement>[];
  _collect(root, width, height, elements);
  return (width: width, height: height, elements: elements);
}

void _collect(
  Map<String, dynamic> node,
  int width,
  int height,
  List<UiElement> out,
) {
  final attributes = switch (node['attributes']) {
    final Map<String, dynamic> attributes => attributes,
    _ => const <String, dynamic>{},
  };
  if (attributes['visible'] != 'false') {
    final bounds = _bounds(attributes);
    final id = _text(attributes['id']);
    final accessibilityId = _text(attributes['accessibilityId']);
    final label = _text(attributes['text']);
    final description = _text(attributes['description']);
    if (bounds != null &&
        bounds.width > 0 &&
        bounds.height > 0 &&
        (id.isNotEmpty || label.isNotEmpty || description.isNotEmpty)) {
      out.add(
        UiElement(
          label: label.isNotEmpty ? label : description,
          id: id.isNotEmpty ? id : accessibilityId,
          value: _text(attributes['originalText']),
          role: _text(attributes['type']),
          left: bounds.left / width,
          top: bounds.top / height,
          right: bounds.right / width,
          bottom: bounds.bottom / height,
          handle: (
            (bounds.left + bounds.right) ~/ 2,
            (bounds.top + bounds.bottom) ~/ 2,
          ),
        ),
      );
    }
  }
  for (final child in switch (node['children']) {
    final List<dynamic> children => children,
    _ => const <dynamic>[],
  }) {
    if (child is Map<String, dynamic>) {
      _collect(child, width, height, out);
    }
  }
}

typedef _Bounds = ({int left, int top, int right, int bottom});

extension on _Bounds {
  int get width => right - left;
  int get height => bottom - top;
}

_Bounds? _bounds(Map<String, dynamic>? attributes) {
  final raw = _text(attributes?['bounds']);
  final match = _boundsPattern.firstMatch(raw);
  if (match == null) return null;
  return (
    left: int.parse(match[1]!),
    top: int.parse(match[2]!),
    right: int.parse(match[3]!),
    bottom: int.parse(match[4]!),
  );
}

final _boundsPattern = RegExp(r'\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]');

String _text(Object? value) => value?.toString().trim() ?? '';

Object? _decode(String source) {
  try {
    return jsonDecode(source);
  } on FormatException catch (e) {
    throw FormatException('Invalid JSON: ${e.message}');
  }
}
