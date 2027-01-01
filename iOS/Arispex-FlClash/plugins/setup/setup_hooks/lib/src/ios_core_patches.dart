import 'dart:io';

import 'package:path/path.dart' as p;

import 'error.dart';
import 'util.dart';

const _registry =
    'source = "registry+https://github.com/rust-lang/crates.io-index"\n';

/// The Concord workspace an iOS build compiles: links to the files of [concord], but for those the patches in
/// `ios/Core/patches` change, which are written out patched. Without patches it is [concord] itself.
Future<String> patchedConcord(
  String rootDir,
  String concord,
  StreamedCommand run,
) async {
  final patches = p.join(rootDir, 'ios', 'Core', 'patches');
  final series = _series(patches);
  if (series.isEmpty) {
    return concord;
  }
  final workspace = p.join(rootDir, 'build', 'concord', 'patched');
  final changed = _patched(concord, series);
  for (final folder in Directory(patches).listSync().whereType<Directory>()) {
    final crate = p.basename(folder.path);
    await _patchCrate(crate, concord, workspace, _series(folder.path), run);
    _useCrate(crate, concord, changed);
  }
  _mirror(concord, workspace, changed, '');
  return workspace;
}

List<String> _series(String folder) {
  final directory = Directory(folder);
  if (!directory.existsSync()) {
    return const [];
  }
  return [
    for (final file in directory.listSync().whereType<File>())
      if (file.path.endsWith('.patch')) file.path,
  ]..sort();
}

/// The files the patches of [series] change, as they leave them, by path.
Map<String, String> _patched(String source, List<String> series) {
  final header = RegExp(r'^\+\+\+ b/(.+)$', multiLine: true);
  final paths = {
    for (final patch in series)
      for (final match in header.allMatches(File(patch).readAsStringSync()))
        match[1]!,
  };
  final work = Directory.systemTemp.createTempSync('concord_patches_');
  try {
    for (final path in paths) {
      final file = File(p.join(source, path));
      final copy = File(p.join(work.path, path));
      ensureDir(copy.parent.path);
      if (file.existsSync()) {
        file.copySync(copy.path);
      }
    }
    for (final patch in series) {
      runCommand('git', ['apply', patch], workingDirectory: work.path);
    }
    return {
      for (final path in paths)
        path: File(p.join(work.path, path)).readAsStringSync(),
    };
  } finally {
    work.deleteSync(recursive: true);
  }
}

/// Writes [crate], which Concord takes from the registry, beside [workspace] with its own patches.
Future<void> _patchCrate(
  String crate,
  String concord,
  String workspace,
  List<String> series,
  StreamedCommand run,
) async {
  final lock = File(p.join(concord, 'Cargo.lock')).readAsStringSync();
  final version = RegExp(
    'name = "$crate"\nversion = "(.+)"',
  ).firstMatch(lock)?.group(1);
  final cargoHome =
      Platform.environment['CARGO_HOME'] ??
      p.join(Platform.environment['HOME'] ?? '', '.cargo');
  final sources = Directory(p.join(cargoHome, 'registry', 'src'));
  Directory? downloaded() => !sources.existsSync()
      ? null
      : sources
            .listSync()
            .map((index) => Directory(p.join(index.path, '$crate-$version')))
            .where((folder) => folder.existsSync())
            .firstOrNull;
  if (downloaded() == null) {
    await run('cargo', ['fetch', '--locked'], workingDirectory: concord);
  }
  final source = downloaded();
  if (source == null) {
    throw BuildException('Cargo has no $crate $version to patch');
  }
  final changed = _patched(source.path, series);
  final files = [
    'Cargo.toml',
    for (final file in Directory(
      p.join(source.path, 'src'),
    ).listSync(recursive: true).whereType<File>())
      p.relative(file.path, from: source.path),
  ];
  for (final path in files) {
    final text =
        changed[path] ?? File(p.join(source.path, path)).readAsStringSync();
    _write(p.join(p.dirname(workspace), crate, path), text);
  }
}

void _useCrate(String crate, String concord, Map<String, String> changed) {
  String text(String path) =>
      changed[path] ?? File(p.join(concord, path)).readAsStringSync();
  changed['Cargo.toml'] = text('Cargo.toml').replaceFirst(
    '[patch.crates-io]\n',
    '[patch.crates-io]\n$crate = { path = "../$crate" }\n',
  );
  changed['Cargo.lock'] = text('Cargo.lock').replaceFirstMapped(
    RegExp(
      '(name = "$crate"\nversion = ".+"\n)${RegExp.escape(_registry)}checksum = ".+"\n',
    ),
    (match) => match[1]!,
  );
}

/// Leaves a file that says so already alone: Cargo rebuilds by the time a file was written.
void _write(String path, String text) {
  if (FileSystemEntity.isLinkSync(path)) {
    Link(path).deleteSync();
  }
  final file = File(path);
  if (!file.existsSync() || file.readAsStringSync() != text) {
    ensureDir(file.parent.path);
    file.writeAsStringSync(text);
  }
}

void _mirror(
  String concord,
  String workspace,
  Map<String, String> changed,
  String path,
) {
  final there = p.join(workspace, path);
  if (FileSystemEntity.isLinkSync(there)) {
    Link(there).deleteSync();
  }
  ensureDir(there);
  final source = p.join(concord, path);
  final names = {
    for (final entry in Directory(source).listSync(followLinks: false))
      p.basename(entry.path),
  }..removeAll(const ['.git', 'target']);
  for (final entry in Directory(there).listSync(followLinks: false)) {
    final name = p.basename(entry.path);
    if (!names.contains(name) && name != 'target') {
      entry.deleteSync(recursive: true);
    }
  }
  for (final name in names) {
    final inner = p.join(path, name);
    final link = p.join(there, name);
    final text = changed[inner];
    if (text != null) {
      _write(link, text);
    } else if (changed.keys.any((file) => p.isWithin(inner, file))) {
      _mirror(concord, workspace, changed, inner);
    } else if (!FileSystemEntity.isLinkSync(link)) {
      if (FileSystemEntity.typeSync(link) != FileSystemEntityType.notFound) {
        File(link).deleteSync(recursive: true);
      }
      Link(link).createSync(p.relative(p.join(source, name), from: there));
    }
  }
}
