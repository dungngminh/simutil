import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:simutil_adb/simutil_adb.dart';
import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';
import 'package:simutil_core/simutil_core.dart';

/// Non-printing keys: Android `AKEYCODE_*`, the character the iOS
/// simulator plugin types for it (AppKit function-key characters) and the
/// W3C key value the Android emulator's gRPC API takes.
final _keys = <LogicalKeyboardKey, (int, String, String)>{
  LogicalKeyboardKey.enter: (66, '\n', 'Enter'),
  LogicalKeyboardKey.numpadEnter: (66, '\n', 'Enter'),
  LogicalKeyboardKey.backspace: (67, '\b', 'Backspace'),
  LogicalKeyboardKey.delete: (112, '', 'Delete'),
  LogicalKeyboardKey.tab: (61, '\t', 'Tab'),
  LogicalKeyboardKey.escape: (111, '\x1b', 'Escape'),
  LogicalKeyboardKey.arrowUp: (19, '', 'ArrowUp'),
  LogicalKeyboardKey.arrowDown: (20, '', 'ArrowDown'),
  LogicalKeyboardKey.arrowLeft: (21, '', 'ArrowLeft'),
  LogicalKeyboardKey.arrowRight: (22, '', 'ArrowRight'),
  LogicalKeyboardKey.home: (122, '', 'Home'),
  LogicalKeyboardKey.end: (123, '', 'End'),
  LogicalKeyboardKey.pageUp: (92, '', 'PageUp'),
  LogicalKeyboardKey.pageDown: (93, '', 'PageDown'),
};

/// Forwards a host key press to [session]: special keys as key codes,
/// anything printable as text, and the select all / copy / paste shortcuts
/// (Cmd+A / C / V, Ctrl on Windows and Linux) as the device's own. Option
/// and AltGr characters are typed. Returns false for keys left to the app
/// (other shortcuts, key-ups, modifiers alone).
bool sendKeyToDevice(DeviceSession session, KeyEvent event) {
  if (event is KeyUpEvent) return false;
  final keyboard = HardwareKeyboard.instance;
  if (session case final DeviceClipboard clipboard
      when _isEditShortcut(event)) {
    final key = event.logicalKey;
    unawaited(
      switch (key) {
        LogicalKeyboardKey.keyA => clipboard.selectAll(),
        LogicalKeyboardKey.keyC => clipboard.copy(),
        _ => _pasteHostClipboard(clipboard),
      }.catchError((Object e) => debugPrint('Shortcut ${key.keyLabel}: $e')),
    );
    return true;
  }
  // Option (macOS) and AltGr (Windows reports Ctrl+Alt) type characters
  // such as @ [ ] { } | ~ on many layouts: send what they type, but leave
  // special keys with a modifier to the app. A plain Alt on Windows and
  // Linux is a shortcut (Linux reports AltGr as a key of its own).
  final alt = keyboard.isAltPressed;
  final control = keyboard.isControlPressed;
  final altTypes =
      alt &&
      switch (defaultTargetPlatform) {
        TargetPlatform.macOS => true,
        TargetPlatform.windows => control,
        _ => false,
      };
  if (keyboard.isMetaPressed || ((alt || control) && !altTypes)) {
    return false;
  }
  final special = altTypes ? null : _keys[event.logicalKey];
  final text = special == null ? _printable(event.character) : null;
  if (special == null && text == null) return false;
  // The emulator's gRPC input and the iOS simulator type ASCII only: leave
  // other characters (€ with Option…) to the app instead of dropping them.
  final asciiOnly = session is EmulatorGrpcSession || session is IosSimSession;
  if (asciiOnly && text != null && text.codeUnits.any((c) => c >= 0x80)) {
    return false;
  }
  switch (session) {
    case final ScrcpySession s:
      special != null ? s.pressKey(special.$1) : s.typeText(text!);
    case final EmulatorGrpcSession s:
      special != null ? s.pressKey(special.$3) : s.typeText(text!);
    case final IosSimSession s:
      unawaited(s.typeText(special?.$2 ?? text!));
    default:
      return false;
  }
  return true;
}

/// [character] when it types something: not a control character nor an
/// AppKit function-key character (macOS reports arrows as U+F700…).
String? _printable(String? character) {
  if (character == null || character.isEmpty) return null;
  final c = character.codeUnitAt(0);
  if (c < 0x20 || c == 0x7f || (c >= 0xF700 && c <= 0xF8FF)) return null;
  return character;
}

/// Select all, copy and paste: Cmd+A / C / V on macOS, Ctrl elsewhere,
/// with no other modifier.
bool _isEditShortcut(KeyEvent event) {
  if (!_editKeys.contains(event.logicalKey)) return false;
  final keyboard = HardwareKeyboard.instance;
  final mac = defaultTargetPlatform == TargetPlatform.macOS;
  return (mac ? keyboard.isMetaPressed : keyboard.isControlPressed) &&
      !(mac ? keyboard.isControlPressed : keyboard.isMetaPressed) &&
      !keyboard.isAltPressed &&
      !keyboard.isShiftPressed;
}

final _editKeys = {
  LogicalKeyboardKey.keyA,
  LogicalKeyboardKey.keyC,
  LogicalKeyboardKey.keyV,
};

Future<void> _pasteHostClipboard(DeviceClipboard session) async {
  final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
  if (text != null && text.isNotEmpty) await session.paste(text);
}
