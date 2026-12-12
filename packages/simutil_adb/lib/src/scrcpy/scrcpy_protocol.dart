import 'dart:convert';
import 'dart:typed_data';

/// Byte layouts of the scrcpy 4.x server protocol (see scrcpy
/// `doc/develop.md`, `Streamer.java`, `test_control_msg_serialize.c`).
abstract final class ScrcpyProtocol {
  /// Codec id of H.264 on the video socket.
  static const codecH264 = 0x68323634;

  static const _flagSession = 0x80000000;
  static const _flagConfig = 1 << 62;
  static const _flagKeyFrame = 1 << 61;
  static const _ptsMask = (1 << 61) - 1;

  static const _msgInjectKeycode = 0;
  static const _msgInjectText = 1;
  static const _msgInjectTouch = 2;
  static const _msgGetClipboard = 8;
  static const _msgSetClipboard = 9;
  static const _msgSetDisplayPower = 10;
  static const _msgResetVideo = 17;

  /// `AKEYCODE_A`.
  static const keyA = 29;

  /// `AMETA_CTRL_ON | AMETA_CTRL_LEFT_ON`.
  static const metaCtrl = 0x3000;

  /// `AKEYCODE_HOME`.
  static const keyHome = 3;

  /// `AKEYCODE_BACK`.
  static const keyBack = 4;

  /// `AKEYCODE_APP_SWITCH`.
  static const keyAppSwitch = 187;

  /// `AKEYCODE_POWER`.
  static const keyPower = 26;

  /// `AKEYCODE_VOLUME_UP`.
  static const keyVolumeUp = 24;

  /// `AKEYCODE_VOLUME_DOWN`.
  static const keyVolumeDown = 25;

  /// Fingers use a regular pointer id; the mouse id (-1) would inject
  /// mouse events instead of touches.
  static const _fingerPointerId = 0;

  /// [frame] prefixed with the codec [config] (SPS/PPS).
  static Uint8List withConfig(Uint8List config, Uint8List frame) =>
      Uint8List(config.length + frame.length)
        ..setAll(0, config)
        ..setAll(config.length, frame);

  /// Encodes `RESET_VIDEO`: restarts the encoder, so a new session, config
  /// and key frame follow right away.
  static Uint8List resetVideo() => Uint8List.fromList([_msgResetVideo]);

  /// Encodes `SET_DISPLAY_POWER`: turns the device's own screen [on] or
  /// off without stopping the capture.
  static Uint8List displayPower(bool on) =>
      Uint8List.fromList([_msgSetDisplayPower, on ? 1 : 0]);

  /// Encodes `GET_CLIPBOARD` after pressing the device's copy key: the
  /// device answers with a clipboard message ([ScrcpyDeviceParser]).
  static Uint8List copy() => Uint8List.fromList([_msgGetClipboard, 1]);

  /// Longest clipboard text the server accepts, in UTF-8 bytes.
  static const maxClipboardLength = (1 << 18) - 14;

  /// Encodes `SET_CLIPBOARD`: sets the device clipboard to [text] (cut at
  /// [maxClipboardLength] bytes) and, with [paste], pastes it.
  static Uint8List setClipboard(String text, {bool paste = false}) {
    final bytes = _utf8Prefix(text, maxClipboardLength);
    final b = ByteData(14)
      ..setUint8(0, _msgSetClipboard)
      ..setUint64(1, 0) // sequence: 0 asks for no ack
      ..setUint8(9, paste ? 1 : 0)
      ..setUint32(10, bytes.length);
    return Uint8List(14 + bytes.length)
      ..setAll(0, b.buffer.asUint8List())
      ..setAll(14, bytes);
  }

  /// [text] as UTF-8, cut to at most [max] bytes at a character boundary.
  static List<int> _utf8Prefix(String text, int max) {
    final bytes = utf8.encode(text);
    if (bytes.length <= max) return bytes;
    var end = max;
    // 10xxxxxx bytes continue a character: back up to its first byte.
    while (end > 0 && bytes[end] & 0xc0 == 0x80) {
      end--;
    }
    return bytes.sublist(0, end);
  }

  /// Encodes `INJECT_KEYCODE` (14 bytes); [action] 0 = down, 1 = up.
  /// [metaState] is Android's `KeyEvent` meta state (e.g. shift `0x1`).
  static Uint8List keycode(int action, int keycode, {int metaState = 0}) {
    final b = ByteData(14)
      ..setUint8(0, _msgInjectKeycode)
      ..setUint8(1, action)
      ..setInt32(2, keycode)
      ..setInt32(6, 0) // repeat
      ..setInt32(10, metaState);
    return b.buffer.asUint8List();
  }

  /// Longest text the server accepts in one `INJECT_TEXT`, in UTF-8 bytes.
  static const maxTextLength = 300;

  /// Encodes `INJECT_TEXT`: type, u32 length, then UTF-8 [text] (at most
  /// [maxTextLength] bytes; longer text is cut).
  static Uint8List text(String text) {
    final bytes = _utf8Prefix(text, maxTextLength);
    final b = ByteData(5)
      ..setUint8(0, _msgInjectText)
      ..setUint32(1, bytes.length);
    return Uint8List(5 + bytes.length)
      ..setAll(0, b.buffer.asUint8List())
      ..setAll(5, bytes);
  }

  /// Encodes `INJECT_TOUCH_EVENT` (32 bytes). [action]: 0 down, 1 up,
  /// 2 move. [x]/[y] are pixels within a [width]x[height] screen.
  static Uint8List touch({
    required int action,
    required int x,
    required int y,
    required int width,
    required int height,
  }) {
    final b = ByteData(32)
      ..setUint8(0, _msgInjectTouch)
      ..setUint8(1, action)
      ..setUint64(2, _fingerPointerId)
      ..setInt32(10, x)
      ..setInt32(14, y)
      ..setUint16(18, width)
      ..setUint16(20, height)
      ..setUint16(22, action == 1 ? 0 : 0xffff) // pressure
      ..setInt32(24, 0) // action button
      ..setInt32(28, 0); // buttons
    return b.buffer.asUint8List();
  }
}

/// One parsed item from the video socket.
sealed class ScrcpyVideoItem {
  const ScrcpyVideoItem();
}

/// A new capture session (start, rotation): the frame size changed.
final class ScrcpyVideoSession extends ScrcpyVideoItem {
  /// Creates a session of [width]x[height] pixels.
  const ScrcpyVideoSession(this.width, this.height);

  /// Frame width in pixels.
  final int width;

  /// Frame height in pixels.
  final int height;
}

/// An encoded packet; [config] packets carry SPS/PPS.
final class ScrcpyPacket extends ScrcpyVideoItem {
  /// Creates a packet holding Annex-B [data].
  const ScrcpyPacket(
    this.data, {
    required this.config,
    this.keyFrame = false,
    this.ptsMicros = 0,
  });

  /// Annex-B NAL units.
  final Uint8List data;

  /// Codec config (SPS/PPS), not a frame.
  final bool config;

  /// IDR frame.
  final bool keyFrame;

  /// Presentation time in microseconds.
  final int ptsMicros;
}

/// Incremental parser for the video socket after the dummy byte:
/// codec id (u32), then 12-byte session packets and 12-byte framed
/// media packets.
class ScrcpyVideoParser {
  final _buffer = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);
  int? _codec;

  /// Codec id once received.
  int? get codec => _codec;

  /// Feeds raw socket bytes; returns every complete item.
  List<ScrcpyVideoItem> add(List<int> bytes) {
    _buffer
      ..add(_pending)
      ..add(bytes);
    final data = _buffer.takeBytes();
    var offset = 0;
    final items = <ScrcpyVideoItem>[];

    if (_codec == null) {
      if (data.length < 4) {
        _pending = data;
        return items;
      }
      _codec = ByteData.sublistView(data, 0, 4).getUint32(0);
      offset = 4;
    }

    while (data.length - offset >= 12) {
      final header = ByteData.sublistView(data, offset, offset + 12);
      final first = header.getUint32(0);
      if (first & ScrcpyProtocol._flagSession != 0) {
        items.add(ScrcpyVideoSession(header.getUint32(4), header.getUint32(8)));
        offset += 12;
        continue;
      }
      final size = header.getUint32(8);
      if (data.length - offset - 12 < size) break;
      final ptsAndFlags = header.getUint64(0);
      items.add(
        ScrcpyPacket(
          Uint8List.sublistView(data, offset + 12, offset + 12 + size),
          config: ptsAndFlags & ScrcpyProtocol._flagConfig != 0,
          keyFrame: ptsAndFlags & ScrcpyProtocol._flagKeyFrame != 0,
          ptsMicros: ptsAndFlags & ScrcpyProtocol._ptsMask,
        ),
      );
      offset += 12 + size;
    }
    _pending = Uint8List.sublistView(data, offset);
    return items;
  }
}

/// Incremental parser for the control socket's device messages; returns
/// the text of each clipboard message (the server sends one whenever the
/// device clipboard changes, and after [ScrcpyProtocol.copy]).
class ScrcpyDeviceParser {
  static const _msgClipboard = 0;
  static const _msgAckClipboard = 1;
  static const _msgUhidOutput = 2;

  Uint8List _pending = Uint8List(0);

  /// Set after an unknown message: later bytes cannot be framed.
  bool _lost = false;

  /// Feeds raw socket bytes; returns every complete clipboard text.
  List<String> add(List<int> bytes) {
    if (_lost) return const [];
    final data =
        (BytesBuilder(copy: false)
              ..add(_pending)
              ..add(bytes))
            .takeBytes();
    final view = ByteData.sublistView(data);
    final texts = <String>[];
    var offset = 0;
    while (offset < data.length) {
      final left = data.length - offset;
      final size = switch (data[offset]) {
        _msgClipboard when left >= 5 => 5 + view.getUint32(offset + 1),
        _msgAckClipboard => 9,
        _msgUhidOutput when left >= 5 => 5 + view.getUint16(offset + 3),
        _msgClipboard || _msgUhidOutput => 0,
        // A newer server's message: its size is unknown, so the rest of
        // the stream cannot be framed.
        _ => -1,
      };
      if (size < 0) {
        _lost = true;
        _pending = Uint8List(0);
        return texts;
      }
      if (size == 0 || left < size) break;
      if (data[offset] == _msgClipboard) {
        texts.add(
          utf8.decode(
            data.sublist(offset + 5, offset + size),
            allowMalformed: true,
          ),
        );
      }
      offset += size;
    }
    _pending = Uint8List.sublistView(data, offset);
    return texts;
  }
}
