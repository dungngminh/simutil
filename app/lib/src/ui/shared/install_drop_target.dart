import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:simutil_app/src/di.dart';
import 'package:simutil_app/src/mcp/tools/tool_context.dart';
import 'package:simutil_app/src/ui/design/design.dart';
import 'package:simutil_app/src/ui/recording_toast.dart';
import 'package:simutil_apple/simutil_apple.dart';
import 'package:simutil_core/simutil_core.dart';

/// Installs app packages dropped from the desktop onto [child]: `.apk` on
/// Android, `.app` / `.ipa` on iOS. Only a booted [device] accepts drops.
class InstallDropTarget extends StatefulWidget {
  const InstallDropTarget({
    super.key,
    required this.device,
    required this.child,
    @visibleForTesting this.automation,
    @visibleForTesting this.iosAutomation,
  });

  final Device device;
  final Widget child;

  /// Installs dropped packages; the MCP tools' automation when null.
  final DeviceAutomation? automation;

  /// Converts device-only iOS builds; the registered one when null.
  final IosAutomation? iosAutomation;

  @override
  State<InstallDropTarget> createState() => _InstallDropTargetState();
}

class _InstallDropTargetState extends State<InstallDropTarget> {
  var _over = false;

  List<String> get _extensions => widget.device.os == DeviceOs.android
      ? const ['.apk']
      : const ['.app', '.ipa'];

  @override
  Widget build(BuildContext context) {
    final t = SimuTokens.of(context);
    return DropTarget(
      enable: widget.device.state == DeviceState.booted,
      onDragEntered: (_) => setState(() => _over = true),
      onDragExited: (_) => setState(() => _over = false),
      onDragDone: (details) {
        setState(() => _over = false);
        _install([for (final f in details.files) f.path]);
      },
      child: Stack(
        children: [
          widget.child,
          if (_over)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  alignment: Alignment.center,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: t.accent.withValues(alpha: 0.12),
                    border: Border.all(color: t.accent, width: 2),
                    borderRadius: BorderRadius.circular(SimuTokens.radius),
                  ),
                  child: Text(
                    'Drop to install',
                    style: t.label.copyWith(color: t.accent),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Installs [paths] on the device they were dropped on. That device and
  /// the toast host are taken now: the row may show another device by the
  /// time a conversion is confirmed, or the tile may close mid-install.
  Future<void> _install(List<String> paths) async {
    final device = widget.device;
    final notices = Notices.of(context);
    final automation = widget.automation ?? getIt<ToolContext>().automation;
    final ios = widget.iosAutomation ?? getIt<IosAutomation>();
    for (final raw in paths) {
      // A dropped `.app` bundle is a directory; macOS may add a slash.
      final path = raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
      final name = path.split(RegExp(r'[/\\]')).last;
      if (!_extensions.any(name.toLowerCase().endsWith)) {
        notices.notice(
          'Cannot install $name',
          subtitle: '${device.name} takes ${_extensions.join(' / ')}',
          tone: NoticeTone.error,
        );
        continue;
      }
      final loading = notices.notice(
        'Installing $name…',
        subtitle: device.name,
        busy: true,
      );
      try {
        await automation.install(device, path);
        notices.notice(
          'Installed $name',
          subtitle: device.name,
          tone: NoticeTone.success,
        );
      } on DeviceOnlyBuildException catch (e) {
        _offerConversion(notices, ios, device, path, e);
      } on Object catch (e) {
        notices.notice(
          'Install failed',
          subtitle: _message(e),
          tone: NoticeTone.error,
        );
      } finally {
        loading();
      }
    }
  }

  /// Asks to convert a device-only build so it runs on the simulator.
  static void _offerConversion(
    Notices notices,
    IosAutomation ios,
    Device device,
    String path,
    DeviceOnlyBuildException e,
  ) {
    notices.toast(
      _offerHeight,
      (close) => SimuToast(
        height: _offerHeight,
        icon: LucideIcons.wandSparkles,
        tone: notices.tokens.accent,
        title: 'Convert for the simulator?',
        subtitle:
            '${e.bundleName} is built for devices. A converted copy runs '
            'on ${device.name}; keychain, app groups and push may not work.',
        subtitleLines: 3,
        onClose: close,
        actions: [
          SimuButton(
            label: 'Convert & install',
            primary: true,
            onPressed: () {
              close();
              _convert(notices, ios, device, path, e.bundleName);
            },
          ),
          SimuButton(label: 'Not now', onPressed: close),
        ],
      ),
    );
  }

  static const _offerHeight = 132.0;

  static Future<void> _convert(
    Notices notices,
    IosAutomation ios,
    Device device,
    String path,
    String name,
  ) async {
    final loading = notices.notice(
      'Converting $name…',
      subtitle: device.name,
      busy: true,
    );
    try {
      await ios.installForSimulator(device, path);
      notices.notice(
        'Installed $name',
        subtitle: device.name,
        tone: NoticeTone.success,
      );
    } on Object catch (e) {
      notices.notice(
        'Install failed',
        subtitle: _message(e),
        tone: NoticeTone.error,
      );
    } finally {
      loading();
    }
  }

  static String _message(Object e) => switch (e) {
    StateError(:final message) => message,
    _ => '$e',
  };
}
