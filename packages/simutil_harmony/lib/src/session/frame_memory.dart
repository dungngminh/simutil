import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// The magic word at the start of the emulator's shared frame segment
/// (`'HMFR'` as little-endian bytes).
const sharedFrameMagic = 0x52464d48;

/// Size of the emulator's frame header, in bytes; pixels follow it.
const sharedFrameHeaderSize = 44;

/// Header of one frame in the emulator's `-streamOutput` shared segment.
typedef SharedFrameHeader = ({
  /// Monotonic frame counter; unchanged while the screen is static.
  int index,

  /// Capture time in microseconds since the Unix epoch.
  int timestampMicros,

  /// Frame width in pixels.
  int width,

  /// Frame height in pixels.
  int height,

  /// Size of the RGBA8888 pixel payload that follows the header.
  int payloadSize,
});

/// Parses [bytes], the first [sharedFrameHeaderSize] bytes of the segment;
/// returns null while a frame is being written or when the header is not
/// understood.
SharedFrameHeader? parseSharedFrameHeader(Uint8List bytes) {
  if (bytes.lengthInBytes < sharedFrameHeaderSize) return null;
  final data = ByteData.sublistView(bytes);
  if (data.getUint32(0, Endian.host) != sharedFrameMagic) return null;
  if (data.getUint32(4, Endian.host) != 1) return null; // ready flag
  final width = data.getUint32(24, Endian.host);
  final height = data.getUint32(28, Endian.host);
  final payload = data.getUint32(40, Endian.host);
  if (width == 0 || height == 0) return null;
  if (payload != width * height * 4) return null;
  return (
    index: data.getUint64(8, Endian.host),
    timestampMicros: data.getUint64(16, Endian.host),
    width: width,
    height: height,
    payloadSize: payload,
  );
}

/// Copies RGBA8888 pixels from [rgba] into the tightly packed RGB888 [rgb],
/// scaling with nearest-neighbour sampling from [sourceWidth]x[sourceHeight]
/// to [width]x[height]. [rgb] must hold `width * height * 3` bytes.
void writeRgbaAsRgb({
  required Uint8List rgba,
  required int sourceWidth,
  required int sourceHeight,
  required Uint8List rgb,
  required int width,
  required int height,
}) {
  if (width <= 0 || height <= 0 || sourceWidth <= 0 || sourceHeight <= 0) {
    return;
  }
  if (rgb.lengthInBytes < width * height * 3 ||
      rgba.lengthInBytes < sourceWidth * sourceHeight * 4) {
    return;
  }
  final columns = Int32List(width);
  for (var x = 0; x < width; x++) {
    columns[x] = ((x * sourceWidth ~/ width) * 4);
  }
  var sourceY = 0;
  var target = 0;
  for (var y = 0; y < height; y++) {
    final nextY = (y * sourceHeight ~/ height) * sourceWidth * 4;
    sourceY = nextY;
    for (var x = 0; x < width; x++) {
      final source = sourceY + columns[x];
      rgb[target++] = rgba[source];
      rgb[target++] = rgba[source + 1];
      rgb[target++] = rgba[source + 2];
    }
  }
}

/// A read-only view of the emulator's POSIX shared-memory frame segment.
///
/// The segment's object is only slightly larger than its frame, and macOS
/// refuses an `mmap` longer than the object, so the mapping starts small
/// (its header is all we need) and grows to the header's payload size.
class SharedFrameSegment {
  SharedFrameSegment._(this._fd, this._map, this._length);

  /// Mapping lengths tried in order; the first that fits the object wins.
  static const _initialLengths = [64 << 20, 16 << 20, 4 << 20, 64 << 10];

  /// Opens the segment called [name] (e.g. `/emu-shm-frame-5555`), or
  /// returns null when it does not exist.
  static SharedFrameSegment? open(String name) {
    final path = name.toNativeUtf8();
    final int fd;
    try {
      fd = _libc.shmOpen(path, _oReadOnly, 0);
    } finally {
      malloc.free(path);
    }
    if (fd < 0) return null;
    for (final length in _initialLengths) {
      final map = _libc.mmap(nullptr, length, _protRead, _mapShared, fd, 0);
      if (map.address == -1) continue;
      return SharedFrameSegment._(fd, map, length).._growToFrame();
    }
    _libc.close(fd);
    return null;
  }

  final int _fd;
  Pointer<Void> _map;
  int _length;
  Uint8List? _view;
  int? _lastIndex;

  /// Remaps with exactly the payload size once the header is readable.
  void _growToFrame() {
    final header = this.header;
    if (header == null) return;
    final needed = header.payloadSize + sharedFrameHeaderSize;
    if (needed <= _length) return;
    final map = _libc.mmap(nullptr, needed, _protRead, _mapShared, _fd, 0);
    if (map.address == -1) return;
    _libc.munmap(_map, _length);
    _map = map;
    _length = needed;
    _view = null;
  }

  /// The header of the newest frame, or null when no frame is ready yet.
  SharedFrameHeader? get header => parseSharedFrameHeader(_bytes);

  Uint8List get _bytes => _view ??= _map.cast<Uint8>().asTypedList(_length);

  /// Copies the newest frame's RGBA pixels, or returns null while nothing
  /// new is ready or a frame is being written (the caller retries later).
  ({SharedFrameHeader header, Uint8List rgba})? copyLatest() {
    _growToFrame();
    final before = header;
    if (before == null) return null;
    if (before.index == _lastIndex) return null;
    if (before.payloadSize > _length - sharedFrameHeaderSize) return null;
    final start = sharedFrameHeaderSize;
    final pixels = Uint8List.fromList(
      _bytes.sublist(start, start + before.payloadSize),
    );
    final after = header;
    if (after == null || after.index != before.index) return null;
    _lastIndex = before.index;
    return (header: before, rgba: pixels);
  }

  /// Unmaps the segment and closes it.
  void close() {
    _view = null;
    _libc.munmap(_map, _length);
    _libc.close(_fd);
  }
}

/// A writable mapping of the RGB888 frame file behind a `SharedFrameTexture`.
class RgbFrameFile {
  RgbFrameFile._(this._map, this._length);

  /// Maps [path], which must already hold [length] bytes.
  static RgbFrameFile? open(String path, int length) {
    if (length <= 0) return null;
    final native = path.toNativeUtf8();
    try {
      final fd = _libc.open(native, _oReadWrite);
      if (fd < 0) return null;
      try {
        final map = _libc.mmap(
          nullptr,
          length,
          _protRead | _protWrite,
          _mapShared,
          fd,
          0,
        );
        if (map.address == -1) return null;
        return RgbFrameFile._(map, length);
      } finally {
        _libc.close(fd);
      }
    } finally {
      malloc.free(native);
    }
  }

  final Pointer<Void> _map;
  final int _length;
  Uint8List? _view;

  /// The mapped bytes, writable in place.
  Uint8List get bytes => _view ??= _map.cast<Uint8>().asTypedList(_length);

  /// Unmaps the file.
  void close() {
    _view = null;
    _libc.munmap(_map, _length);
  }
}

// POSIX constants shared by macOS and Linux.
const _oReadOnly = 0x0000;
const _oReadWrite = 0x0002;
const _protRead = 0x1;
const _protWrite = 0x2;
const _mapShared = 0x0001;

final _libc = _Libc();

class _Libc {
  _Libc()
    : _library = Platform.isMacOS
          ? DynamicLibrary.open('libSystem.B.dylib')
          : DynamicLibrary.process();

  final DynamicLibrary _library;

  late final shmOpen = _library
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Int32, Uint32),
        int Function(Pointer<Utf8>, int, int)
      >('shm_open');

  late final open = _library
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Int32),
        int Function(Pointer<Utf8>, int)
      >('open');

  late final close = _library
      .lookupFunction<Int32 Function(Int32), int Function(int)>('close');

  late final mmap = _library
      .lookupFunction<
        Pointer<Void> Function(
          Pointer<Void>,
          UintPtr,
          Int32,
          Int32,
          Int32,
          Int64,
        ),
        Pointer<Void> Function(Pointer<Void>, int, int, int, int, int)
      >('mmap');

  late final munmap = _library
      .lookupFunction<
        Int32 Function(Pointer<Void>, UintPtr),
        int Function(Pointer<Void>, int)
      >('munmap');
}
