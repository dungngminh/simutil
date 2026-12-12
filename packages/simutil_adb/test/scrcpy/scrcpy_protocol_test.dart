import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:simutil_adb/src/scrcpy/scrcpy_protocol.dart';

void main() {
  test('touch matches scrcpy serialize test layout', () {
    final bytes = ScrcpyProtocol.touch(
      action: 0,
      x: 100,
      y: 200,
      width: 1080,
      height: 1920,
    );
    expect(bytes, hasLength(32));
    expect(bytes.sublist(0, 2), [2, 0]);
    expect(bytes.sublist(10, 22), [
      0,
      0,
      0,
      0x64,
      0,
      0,
      0,
      0xc8,
      0x04,
      0x38,
      0x07,
      0x80,
    ]);
    expect(bytes.sublist(22, 24), [0xff, 0xff]);
  });

  test('keycode is 14 bytes', () {
    expect(ScrcpyProtocol.keycode(1, 66), [
      0,
      1,
      0,
      0,
      0,
      0x42,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
      0,
    ]);
  });

  test('keycode carries the meta state', () {
    expect(ScrcpyProtocol.keycode(0, 29, metaState: 0x1000).sublist(10), [
      0,
      0,
      0x10,
      0,
    ]);
  });

  test('text is type, u32 length, UTF-8; cut at the server limit', () {
    expect(ScrcpyProtocol.text('hé'), [1, 0, 0, 0, 3, 0x68, 0xc3, 0xa9]);
    final long = ScrcpyProtocol.text('a' * 400);
    expect(long.length, 5 + ScrcpyProtocol.maxTextLength);
    expect(long.sublist(1, 5), [0, 0, 1, 0x2c]);
  });

  test('parser splits codec, session and packets across chunks', () {
    final b = BytesBuilder()
      ..add(_u32(ScrcpyProtocol.codecH264))
      ..add([..._u32(0x80000000), ..._u32(720), ..._u32(1280)])
      ..add([..._u64(1 << 62), ..._u32(3), 1, 2, 3])
      ..add([..._u64(42), ..._u32(2), 9, 9]);
    final bytes = b.takeBytes();

    final parser = ScrcpyVideoParser();
    final items = [
      ...parser.add(bytes.sublist(0, 7)),
      ...parser.add(bytes.sublist(7, 30)),
      ...parser.add(bytes.sublist(30)),
    ];

    expect(parser.codec, ScrcpyProtocol.codecH264);
    expect(items, hasLength(3));
    expect((items[0] as ScrcpyVideoSession).height, 1280);
    expect((items[1] as ScrcpyPacket).config, isTrue);
    expect((items[1] as ScrcpyPacket).data, [1, 2, 3]);
    expect((items[2] as ScrcpyPacket).config, isFalse);
  });

  test('set clipboard matches scrcpy serialize test layout', () {
    expect(ScrcpyProtocol.setClipboard('hé', paste: true), [
      9, ...List.filled(8, 0), 1, 0, 0, 0, 3, 0x68, 0xc3, 0xa9, //
    ]);
    expect(ScrcpyProtocol.copy(), [8, 1]);
  });

  test('text is cut at a character boundary', () {
    // 299 ASCII bytes, then a 2-byte é straddling the 300-byte limit.
    final cut = ScrcpyProtocol.text('${'a' * 299}é');
    expect(cut.length, 5 + 299);
  });

  test('device parser returns clipboard texts across chunks', () {
    final bytes = [
      1, ..._u64(7), // ack clipboard
      2, 0, 1, ...[0, 2], 9, 9, // uhid output
      0, ..._u32(3), 0x68, 0xc3, 0xa9, // clipboard "hé"
      0, ..._u32(1), 0x61,
    ];
    final parser = ScrcpyDeviceParser();
    expect(
      [
        for (var i = 0; i < bytes.length; i += 3)
          ...parser.add(bytes.sublist(i, (i + 3).clamp(0, bytes.length))),
      ],
      ['hé', 'a'],
    );
  });

  test('device parser stops at an unknown message', () {
    final parser = ScrcpyDeviceParser();
    expect(parser.add([0, ..._u32(1), 0x61, 99, 0, ..._u32(1), 0x62]), ['a']);
    expect(parser.add([0, ..._u32(1), 0x63]), isEmpty);
  });
}

List<int> _u32(int v) => (ByteData(4)..setUint32(0, v)).buffer.asUint8List();
List<int> _u64(int v) => (ByteData(8)..setUint64(0, v)).buffer.asUint8List();
