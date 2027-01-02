import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:notation_content/collab/replica.dart';
import 'package:notation_content/data/note_data.dart';
import 'package:notation_content/data/note_file.dart';
import 'package:notes/devicesync/note_merge.dart';
import 'package:notation_content/models/page_background.dart';
import 'package:notation_content/models/image_item.dart';
import 'package:notation_content/search/search_query.dart';

void main() {
  NoteFileParts makeParts(
    String id, {
    String documentText = 'hello',
    Uint8List? pdf,
    List<NoteAiRow> ai = const [],
    InkReadingParts ink = InkReadingParts.none,
    Map<String, Uint8List> images = const {},
    Map<String, String> imageExtensions = const {},
    List<ImageItem> pageImages = const [],
  }) {
    final note = NoteData(
      id: id,
      documentText: documentText,
      pdfName: pdf != null ? 'doc.pdf' : null,
    );
    if (pageImages.isNotEmpty) {
      note.images[0] = pageImages;
    }
    return NoteFileParts(
      note,
      pdf: pdf,
      ai: ai,
      ink: ink,
      images: images,
      imageExtensions: imageExtensions,
    );
  }

  test('merges remote handwriting corrections when onLocal is true without discarding ink-only changes', () {
    final base = encodeNoteFile(makeParts(
      'n1',
      ink: const InkReadingParts(
        texts: [
          InkText(
            key: 'b1',
            page: 0,
            text: 'helo',
            bounds: Rect.fromLTRB(0, 0, 10, 10),
          ),
          InkText(
            key: 'b2',
            page: 0,
            text: 'old fix',
            bounds: Rect.fromLTRB(0, 20, 10, 30),
            corrected: true,
            ids: 's2',
            correctedAt: 1000,
          ),
        ],
        reads: [
          (key: 'r1', ids: 's1', text: 'helo', latex: null, place: null),
        ],
      ),
    ));

    // local changes PDF so onLocal == true, and keeps an older correction on b2
    final local = encodeNoteFile(makeParts(
      'n1',
      pdf: Uint8List.fromList([1, 2, 3, 4]),
      ink: const InkReadingParts(
        texts: [
          InkText(
            key: 'b1',
            page: 0,
            text: 'helo',
            bounds: Rect.fromLTRB(0, 0, 10, 10),
          ),
          InkText(
            key: 'b2',
            page: 0,
            text: 'local older fix',
            bounds: Rect.fromLTRB(0, 20, 10, 30),
            corrected: true,
            ids: 's2',
            correctedAt: 2000,
          ),
        ],
        reads: [
          (key: 'r1', ids: 's1', text: 'helo', latex: null, place: null),
        ],
      ),
    ));

    // theirs has no element/property/ai changes, only handwriting corrections + new block/read
    final theirs = encodeNoteFile(makeParts(
      'n1',
      ink: const InkReadingParts(
        texts: [
          InkText(
            key: 'b1',
            page: 0,
            text: 'hello',
            bounds: Rect.fromLTRB(0, 0, 10, 10),
            corrected: true,
            ids: 's1',
            correctedAt: 3000,
          ),
          InkText(
            key: 'b2',
            page: 0,
            text: 'remote newer fix',
            bounds: Rect.fromLTRB(0, 20, 10, 30),
            corrected: true,
            ids: 's2',
            correctedAt: 5000,
          ),
          InkText(
            key: 'b3',
            page: 0,
            text: 'extra block',
            bounds: Rect.fromLTRB(0, 40, 10, 50),
          ),
        ],
        reads: [
          (key: 'r1', ids: 's1', text: 'helo', latex: null, place: null),
          (key: 'r2', ids: 's3', text: 'extra', latex: null, place: null),
        ],
      ),
    ));

    final result = NoteMerge.merge(
      base: NoteMerge.slim(base)!,
      local: local,
      theirs: theirs,
    )!;
    final parsed = decodeNoteFile(result.bytes);
    final byKey = {for (final t in parsed.ink.texts) t.key: t};
    expect(byKey['b1']?.text, 'hello');
    expect(byKey['b1']?.corrected, isTrue);
    expect(byKey['b2']?.text, 'remote newer fix');
    expect(byKey['b2']?.correctedAt, 5000);
    expect(byKey['b3']?.text, 'extra block');
    expect(parsed.ink.reads.map((r) => r.key).toSet(), {'r1', 'r2'});
    expect(parsed.pdf, Uint8List.fromList([1, 2, 3, 4]));
    expect(result.conflicts, 0);
  });

  test('preserves a local image larger than maxPeerImageBytes during three-way merge', () {
    final bigSize = maxPeerImageBytes + 1;
    final bigBytes = Uint8List(bigSize);
    bigBytes[0] = 0x89;
    bigBytes[bigSize - 1] = 0x42;

    final base = encodeNoteFile(makeParts('n2', documentText: 'base'));
    final local = encodeNoteFile(makeParts(
      'n2',
      documentText: 'base',
      images: {'img-big': bigBytes},
      imageExtensions: {'img-big': 'bin'},
      pageImages: [
        ImageItem(
          id: 'img-big',
          path: 'img-big.bin',
          position: const Offset(10, 20),
          size: const Size(100, 100),
        ),
      ],
    ));
    // theirs changed nothing in attachments (so onLocal == false, local image flows through Replica.apply)
    final theirs = encodeNoteFile(makeParts('n2', documentText: 'theirs text'));

    final result = NoteMerge.merge(
      base: NoteMerge.slim(base)!,
      local: local,
      theirs: theirs,
    )!;
    final parsed = decodeNoteFile(result.bytes);
    expect(parsed.note.documentText, 'theirs text');
    expect(parsed.images['img-big']?.bytes.length, bigSize);
    expect(parsed.images['img-big']?.bytes[0], 0x89);
    expect(parsed.images['img-big']?.bytes[bigSize - 1], 0x42);
  });

  test('merges newly created AI items symmetrically regardless of onLocal', () {
    final tBase = DateTime(2026, 1, 1);
    final tNew = DateTime(2026, 1, 2);
    final baseItem = NoteAiRow(
      noteId: 'n3',
      kind: 'summary',
      key: 'base',
      content: 'base summary',
      createdAt: tBase,
    );
    final localNew = NoteAiRow(
      noteId: 'n3',
      kind: 'summary',
      key: 'local-new',
      content: 'local summary',
      createdAt: tNew,
    );
    final theirsNew = NoteAiRow(
      noteId: 'n3',
      kind: 'summary',
      key: 'theirs-new',
      content: 'theirs summary',
      createdAt: tNew,
    );

    final base = encodeNoteFile(makeParts('n3', ai: [baseItem]));

    // Case 1: onLocal == false (neither changed PDF/audio)
    final localPlain = encodeNoteFile(makeParts('n3', ai: [baseItem, localNew]));
    final theirsPlain = encodeNoteFile(makeParts('n3', ai: [baseItem, theirsNew]));
    final r1 = NoteMerge.merge(
      base: NoteMerge.slim(base)!,
      local: localPlain,
      theirs: theirsPlain,
    )!;
    expect(
      decodeNoteFile(r1.bytes).ai.map((r) => r.key).toSet(),
      {'base', 'local-new', 'theirs-new'},
    );

    // Case 2: onLocal == true (local changed PDF)
    final localPdf = encodeNoteFile(makeParts(
      'n3',
      pdf: Uint8List.fromList([7, 8, 9]),
      ai: [baseItem, localNew],
    ));
    final r2 = NoteMerge.merge(
      base: NoteMerge.slim(base)!,
      local: localPdf,
      theirs: theirsPlain,
    )!;
    expect(
      decodeNoteFile(r2.bytes).ai.map((r) => r.key).toSet(),
      {'base', 'local-new', 'theirs-new'},
    );

    // Case 3: deletion of an unmodified base non-userMade item is symmetric in both directions
    final localDeleted = encodeNoteFile(makeParts('n3', ai: [localNew]));
    final r3 = NoteMerge.merge(
      base: NoteMerge.slim(base)!,
      local: localDeleted,
      theirs: theirsPlain,
    )!;
    expect(
      decodeNoteFile(r3.bytes).ai.map((r) => r.key).toSet(),
      {'local-new', 'theirs-new'},
    );

    final theirsDeleted = encodeNoteFile(makeParts('n3', ai: [theirsNew]));
    final r4 = NoteMerge.merge(
      base: NoteMerge.slim(base)!,
      local: localPlain,
      theirs: theirsDeleted,
    )!;
    expect(
      decodeNoteFile(r4.bytes).ai.map((r) => r.key).toSet(),
      {'local-new', 'theirs-new'},
    );
  });

  test('merges disjoint offline documentText line edits without conflict', () {
    const baseText = 'Line 1\nLine 2\nLine 3\nLine 4';
    const localText = 'Line 1 local\nLine 2\nLine 3\nLine 4';
    const theirsText = 'Line 1\nLine 2\nLine 3\nLine 4 theirs';

    final base = encodeNoteFile(makeParts('doc-disjoint', documentText: baseText));
    final local = encodeNoteFile(makeParts('doc-disjoint', documentText: localText));
    final theirs = encodeNoteFile(makeParts('doc-disjoint', documentText: theirsText));

    final result = NoteMerge.merge(
      base: NoteMerge.slim(base)!,
      local: local,
      theirs: theirs,
    )!;
    expect(result.conflicts, 0);
    expect(
      decodeNoteFile(result.bytes).note.documentText,
      'Line 1 local\nLine 2\nLine 3\nLine 4 theirs',
    );
  });

  test('reports a conflict when offline documentText edits overlap on the same line', () {
    const baseText = 'Line 1\nLine 2\nLine 3';
    const localText = 'Line 1\nLine 2 local\nLine 3';
    const theirsText = 'Line 1\nLine 2 theirs\nLine 3';

    final base = encodeNoteFile(makeParts('doc-overlap', documentText: baseText));
    final local = encodeNoteFile(makeParts('doc-overlap', documentText: localText));
    final theirs = encodeNoteFile(makeParts('doc-overlap', documentText: theirsText));

    final result = NoteMerge.merge(
      base: NoteMerge.slim(base)!,
      local: local,
      theirs: theirs,
    )!;
    expect(result.conflicts, 1);
    expect(decodeNoteFile(result.bytes).note.documentText, theirsText);
  });

  NoteData page({PageBackground background = PageBackground.blank, bool landscape = false, InkLook? look, String title = 'T'}) {
    final n = NoteData(id: 'setup', title: title, background: background, landscape: landscape);
    if (look != null) n.inkLooks[look.id] = look;
    return n;
  }

  test('settings of the pages changed on different sides are all kept, without a copy', () {
    final result = NoteMerge.merge(
      base: NoteMerge.slim(encodeNoteFile(NoteFileParts(page())))!,
      local: encodeNoteFile(NoteFileParts(page(background: PageBackground.grid))),
      theirs: encodeNoteFile(NoteFileParts(page(landscape: true))),
    )!;
    expect(result.conflicts, 0);
    final got = decodeNoteFile(result.bytes).note;
    expect((got.background, got.landscape), (PageBackground.grid, true));
  });

  test('how handwriting is shown is kept where one side does not have it', () {
    final look = InkLook(ids: const ['s1'], print: 'p', text: 'read', at: 5);
    final base = NoteMerge.slim(encodeNoteFile(NoteFileParts(page(look: look))))!;
    final withIt = encodeNoteFile(NoteFileParts(page(look: look, title: 'with')));
    final without = encodeNoteFile(NoteFileParts(page(title: 'T', landscape: true)));
    for (final (local, theirs) in [(withIt, without), (without, withIt)]) {
      final got = decodeNoteFile(NoteMerge.merge(base: base, local: local, theirs: theirs)!.bytes).note;
      expect(got.inkLooks.values.single.shown, isTrue);
      expect((got.title, got.landscape), ('with', true));
    }
  });
}
