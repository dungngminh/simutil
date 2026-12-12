import 'dart:io';

var _writes = 0;

/// Writes [content] to [file] through a temporary file and a rename, so a
/// reader (the TUI and a CLI command may run at once) never sees it empty
/// or half written, and quitting mid-write keeps the old file.
///
/// The temporary name is unique per process and write: two writers sharing
/// one would rename each other's half-written file into place. A symlink
/// (e.g. into a dotfiles repository) is written through, not replaced, and
/// an existing file keeps its permissions.
Future<void> writeAtomically(File file, String content) async {
  final target = await _target(file);
  final tmp = File('${target.path}.$pid.${_writes++}.tmp');
  try {
    // A copy carries the file's mode (e.g. 0600) over to the new file; a
    // fresh one would get the umask's default.
    if (await target.exists()) await target.copy(tmp.path);
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(target.path);
  } catch (_) {
    if (await tmp.exists()) await tmp.delete();
    rethrow;
  }
}

/// The file a write to [file] lands in: the end of its symlink chain, so
/// the rename replaces that and keeps the links, also when the target does
/// not exist yet.
Future<File> _target(File file) async {
  var path = file.path;
  // A bound against link loops.
  for (var hops = 0; hops < 32; hops++) {
    if (!await FileSystemEntity.isLink(path)) break;
    final link = Link(path);
    final target = await link.target();
    path = File(target).isAbsolute
        ? target
        : '${link.parent.path}${Platform.pathSeparator}$target';
  }
  return File(path);
}
