import 'dart:io';

import 'package:simutil_shared/src/atomic_write.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('simutil_atomic_'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('overlapping writes each land whole and leave no temp files', () async {
    final file = File('${dir.path}/state.json');
    final a = 'a' * 200000;
    final b = 'b' * 200000;

    await Future.wait([writeAtomically(file, a), writeAtomically(file, b)]);

    expect(file.readAsStringSync(), anyOf(a, b));
    expect(dir.listSync().map((e) => e.path), [file.path]);
  });

  test('writes through a symlink and keeps it', () async {
    final real = File('${dir.path}/real.yaml')..writeAsStringSync('old');
    final link = Link('${dir.path}/settings.yaml')..createSync(real.path);

    await writeAtomically(File(link.path), 'new');

    expect(FileSystemEntity.isLinkSync(link.path), isTrue);
    expect(real.readAsStringSync(), 'new');
    expect(dir.listSync().map((e) => e.path).toSet(), {real.path, link.path});
  }, testOn: '!windows');

  test('creates a missing symlink target and keeps the link', () async {
    final link = Link('${dir.path}/settings.yaml')..createSync('real.yaml');

    await writeAtomically(File(link.path), 'new');

    expect(FileSystemEntity.isLinkSync(link.path), isTrue);
    expect(File('${dir.path}/real.yaml').readAsStringSync(), 'new');
  }, testOn: '!windows');

  test('keeps the file mode', () async {
    final file = File('${dir.path}/settings.yaml')..writeAsStringSync('old');
    await Process.run('chmod', ['600', file.path]);

    await writeAtomically(file, 'new');

    expect(file.readAsStringSync(), 'new');
    expect(file.statSync().mode & 0x1ff, 0x180); // 0600
  }, testOn: '!windows');

  test('refuses a symlink loop instead of replacing a link', () async {
    final a = Link('${dir.path}/a')..createSync('b');
    Link('${dir.path}/b').createSync('a');

    await expectLater(
      writeAtomically(File(a.path), 'new'),
      throwsA(isA<FileSystemException>()),
    );
    expect(FileSystemEntity.isLinkSync(a.path), isTrue);
  }, testOn: '!windows');

  test('follows a chain of 32 links', () async {
    final real = File('${dir.path}/real')..writeAsStringSync('old');
    var next = real.path;
    for (var i = 32; i > 0; i--) {
      next = (Link('${dir.path}/l$i')..createSync(next)).path;
    }

    await writeAtomically(File(next), 'new');

    expect(real.readAsStringSync(), 'new');
    expect(FileSystemEntity.isLinkSync(next), isTrue);
  }, testOn: '!windows');
}
