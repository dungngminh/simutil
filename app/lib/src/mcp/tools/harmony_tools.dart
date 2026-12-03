import 'dart:convert';

import 'package:simutil_app/src/mcp/mcp_server.dart';
import 'package:simutil_app/src/mcp/tools/tool_context.dart';
import 'package:simutil_core/simutil_core.dart';

/// HarmonyOS discovery, screenshots and taps for agents.
///
/// These do not need a SimUtil stream: hdc talks to the device directly, so
/// they work before streaming support exists.
List<McpTool> harmonyTools(ToolContext c) => [
  McpTool(
    name: 'harmony_list_devices',
    description:
        'HarmonyOS hardware devices and emulators with their id, state and '
        'OS version.',
    handler: (_) async {
      final harmony = c.harmony;
      if (harmony == null) throw StateError('HarmonyOS support is not loaded');
      await c.devices.refresh(silent: true);
      final state = c.devices.stateValue;
      return c.text([
        for (final d in [...state.harmonyDevices, ...state.harmonySimulators])
          {
            'id': d.id,
            'name': d.name,
            'type': d.type.name,
            'state': d.state.label,
            'platform': d.platform,
          },
      ]);
    },
  ),
  McpTool(
    name: 'harmony_screenshot',
    description: 'PNG screenshot of a HarmonyOS device or emulator.',
    properties: deviceArg,
    required: ['device'],
    handler: (args) async {
      final harmony = c.harmony;
      if (harmony == null) throw StateError('HarmonyOS support is not loaded');
      final device = _harmonyDevice(c, args);
      final bytes = await harmony.screenshot(device.id);
      return [
        {'type': 'image', 'data': base64Encode(bytes), 'mimeType': 'image/png'},
      ];
    },
  ),
  McpTool(
    name: 'harmony_tap',
    description:
        'Tap a HarmonyOS device at x,y normalized to 0..1 of the screen, or '
        'on the widget whose id or label matches widgetId.',
    properties: {
      ...deviceArg,
      'x': point,
      'y': point,
      'widgetId': {'type': 'string'},
    },
    required: ['device'],
    handler: (args) async {
      final harmony = c.harmony;
      if (harmony == null) throw StateError('HarmonyOS support is not loaded');
      final device = _harmonyDevice(c, args);
      if (args['widgetId'] case final String widgetId
          when widgetId.isNotEmpty) {
        await harmony.tapWidget(device.id, widgetId);
        return c.text('Tapped widget $widgetId');
      }
      final x = args['x'];
      final y = args['y'];
      if (x is! num || y is! num) {
        throw ArgumentError('Provide x and y (0..1) or widgetId');
      }
      final (width, height) = await harmony.screenSize(device.id);
      final px = (x.toDouble() * width).round();
      final py = (y.toDouble() * height).round();
      await harmony.tap(device.id, px, py);
      return c.text('Tapped ($px, $py)');
    },
  ),
];

Device _harmonyDevice(ToolContext c, Map<String, Object?> args) {
  final device = c.find(args);
  if (device.os != DeviceOs.harmony) {
    throw ArgumentError('${device.name} is not a HarmonyOS device');
  }
  return device;
}
