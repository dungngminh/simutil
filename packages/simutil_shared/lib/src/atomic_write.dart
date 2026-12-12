import 'dart:io';

var _writes = 0;

/// Writes [content] to [file] through a temporary file and a rename, so a
/// reader (the TUI and a CLI command may run at once) never sees it empty
/// or half written, and quitting mid-write keeps the old file.
///
/// The temporary name is unique per process and write: two writers sharing
/// one would rename each other's half-written file into place. A symlink
/// (e.g. into a dotfiles repository) is written through, not replaced.
Future<void> writeAtomically(File file, String content) async {
  final target = await _target(file);
  final tmp = File('${target.path}.$pid.${_writes++}.tmp');
  try {
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(target.path);
  } catch (_) {
    if (await tmp.exists()) await tmp.delete();
    rethrow;
  }
}

/// The file a write to [file] lands in: a symlink's target, so the rename
/// replaces that and keeps the link. A dangling link is replaced.
Future<File> _target(File file) async {
  if (!await FileSystemEntity.isLink(file.path)) return file;
  try {
    return File(await file.resolveSymbolicLinks());
  } on FileSystemException {
    return file;
  }
}
