import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:setup_hooks/src/ios_core_patches.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late String concord;

  File file(String path) => File(p.join(root.path, path));

  void write(String path, String text) => file(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  setUp(() {
    root = Directory.systemTemp.createTempSync('ios_core_patches_');
    concord = p.join(root.path, 'concord');
    write('concord/crates/one/src/lib.rs', 'one\n');
    write('concord/crates/one/src/kept.rs', 'kept\n');
    write('concord/crates/two/src/lib.rs', 'two\n');
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<String> patched() => patchedConcord(
    root.path,
    concord,
    (_, _, {workingDirectory, environment}) async {},
  );

  void patch(String name, String from, String to) => write(
    'ios/Core/patches/$name.patch',
    '--- a/crates/one/src/lib.rs\n+++ b/crates/one/src/lib.rs\n'
        '@@ -1 +1 @@\n-$from\n+$to\n',
  );

  test('builds Concord itself without patches', () async {
    expect(await patched(), concord);
  });

  test('applies the patches in order and leaves Concord as it is', () async {
    patch('01-first', 'one', 'first');
    patch('02-second', 'first', 'second');

    final workspace = await patched();

    String read(String path) =>
        File(p.join(workspace, path)).readAsStringSync();
    expect(read('crates/one/src/lib.rs'), 'second\n');
    expect(read('crates/one/src/kept.rs'), 'kept\n');
    expect(
      FileSystemEntity.isLinkSync(p.join(workspace, 'crates', 'two')),
      isTrue,
    );
    expect(file('concord/crates/one/src/lib.rs').readAsStringSync(), 'one\n');
  });

  test('leaves what stays the same alone, and follows what does not', () async {
    patch('01-first', 'one', 'first');
    final written = File(p.join(await patched(), 'crates/one/src/lib.rs'));
    written.setLastModifiedSync(DateTime(2020));
    await patched();
    expect(written.lastModifiedSync(), DateTime(2020));

    file('concord/crates/one/src/kept.rs').deleteSync();
    file('ios/Core/patches/01-first.patch').deleteSync();
    patch('02-other', 'one', 'other');
    await patched();
    expect(written.readAsStringSync(), 'other\n');
    expect(File(p.join(written.parent.path, 'kept.rs')).existsSync(), isFalse);
  });

  test('says which patch no longer applies', () async {
    patch('01-first', 'gone', 'first');
    await expectLater(
      patched(),
      throwsA(predicate((error) => '$error'.contains('01-first.patch'))),
    );
  });
}
