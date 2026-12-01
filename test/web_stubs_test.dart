import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/web/blob_url_io.dart' as blob;
import 'package:notes/web/browser_threads.dart';
import 'package:notes/web/picked_file.dart';
import 'package:notes/web/temporary_session.dart';
import 'package:notes/web/web_files.dart';
import 'support/temp_dir.dart';

/// What lib/web/ does where there is no browser: the files of the web are plain files, a browser's one-tab things do nothing, and what
/// only a browser can do says so loudly instead of quietly giving nothing. (The browser side itself needs a browser to run.)
void main() {
  group('on a computer the web helpers step aside', () {
    test('a model gets one thread when it is not asked for in a browser', () {
      expect(browserThreads(), 1);
    });

    test('a session is never temporary, and ending or marking one changes nothing', () async {
      expect(temporaryMarked, isFalse);
      markTemporary();
      expect(temporaryMarked, isFalse, reason: 'there is no browser to remember it in');
      endTemporary();
      await wipeEndedTemporarySession();
      warnBeforeLeaving(true);
      warnBeforeLeaving(false);
      setSignedInFlag(true);
    });

    test('files are on the disk: installing, keeping, ensuring and releasing do nothing, and bytes are read from the disk', () async {
      installWebFiles();
      await keepWebFiles(Object());
      final dir = await Directory.systemTemp.createTemp('web_stubs');
      addTearDown(() => deleteTree(dir));
      final file = File('${dir.path}/a.bin')..writeAsBytesSync([1, 2, 3]);
      await ensureWebFile(file.path);
      expect(await webFileBytes(file.path), Uint8List.fromList([1, 2, 3]));
      await releaseWebFile(file.path);
      expect(file.existsSync(), isTrue, reason: 'letting go of a file in a browser must not delete it from a disk');
      await expectLater(webFileBytes('${dir.path}/missing.bin'), throwsA(isA<FileSystemException>()));
    });

    test('an address for bytes in memory is only for browsers, and says so', () {
      expect(() => blob.blobUrlOf(Uint8List(1), 'text/plain'), throwsUnsupportedError);
      expect(() => blob.handOverBytes(Uint8List(1)), throwsUnsupportedError);
      blob.revokeBlobUrl('blob:nothing');
      blob.forgetBytes('nothing');
    });
  });

  group('a picked file', () {
    test('nothing picked is no path', () async {
      expect(await pickedPath(null), isNull);
    });
  });
}
