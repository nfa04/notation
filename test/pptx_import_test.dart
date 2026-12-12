import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/import/pptx_convert.dart';
import 'package:notes/import/pptx_import.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/native_libs.dart';
import 'support/temp_dir.dart';

const _ns = 'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"';
const _rel = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

PptxFonts _fonts() {
  Uint8List f(String n) => File('assets/fonts/$n.ttf').readAsBytesSync();
  const files = {'sans': 'LiberationSans', 'serif': 'LiberationSerif', 'mono': 'LiberationMono'};
  const styles = {'': 'Regular', '-bold': 'Bold', '-italic': 'Italic', '-bolditalic': 'BoldItalic'};
  return {
    for (final k in files.keys)
      for (final s in styles.keys) '$k$s': f('${files[k]}-${styles[s]}'),
    'symbols': f('DejaVuSans'),
    'symbols-bold': f('DejaVuSans-Bold'),
  };
}

String _rels(Map<String, String> r) =>
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${r.entries.map((e) => '<Relationship Id="${e.key}" Type="$_rel/${e.value.split('|').first}" Target="${e.value.split('|').last}"/>').join()}</Relationships>';

Uint8List _zip(Map<String, Object> files) {
  final a = Archive();
  files.forEach((name, data) => a.addFile(ArchiveFile.bytes(name, data is String ? utf8.encode(data) : data as List<int>)));
  return Uint8List.fromList(ZipEncoder().encodeBytes(a));
}

String _title(String text) =>
    '<p:sp><p:nvSpPr><p:cNvPr id="2" name="Title"/><p:cNvSpPr/><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:p><a:r><a:t>$text</a:t></a:r></a:p></p:txBody></p:sp>';

String _slide(String shapes) => '<p:sld $_ns><p:cSld><p:spTree><p:nvGrpSpPr/><p:grpSpPr/>$shapes</p:spTree></p:cSld></p:sld>';

String _notes(String text) =>
    '<p:notes $_ns><p:cSld><p:spTree><p:nvGrpSpPr/><p:grpSpPr/>'
    '<p:sp><p:nvSpPr><p:cNvPr id="2" name="img"/><p:cNvSpPr/><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr><p:spPr/></p:sp>'
    '<p:sp><p:nvSpPr><p:cNvPr id="3" name="n"/><p:cNvSpPr/><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/>${text.split('|').map((t) => '<a:p><a:r><a:t>$t</a:t></a:r></a:p>').join()}</p:txBody></p:sp>'
    '</p:spTree></p:cSld></p:notes>';

String _cell(String text, {bool bold = false}) => '<a:tc><a:txBody><a:bodyPr/><a:p><a:r><a:rPr sz="2000"${bold ? ' b="1"' : ''}/><a:t>$text</a:t></a:r></a:p></a:txBody><a:tcPr/></a:tc>';

/// A 16:9 deck of three slides: title and bullets (the placeholders take their place from the layout), a picture, a chart and a line, a
/// table; the first and the third have speaker notes.
Uint8List _deck({bool notes = true}) {
  final png = img.encodePng(img.Image(width: 20, height: 10)..clear(img.ColorRgb8(200, 30, 30)));
  return _zip({
    '[Content_Types].xml': '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>',
    'ppt/presentation.xml':
        '<p:presentation $_ns><p:sldIdLst><p:sldId id="256" r:id="rId1"/><p:sldId id="257" r:id="rId2"/><p:sldId id="258" r:id="rId3"/></p:sldIdLst><p:sldSz cx="12192000" cy="6858000"/></p:presentation>',
    'ppt/_rels/presentation.xml.rels': _rels({'rId1': 'slide|slides/slide1.xml', 'rId2': 'slide|slides/slide2.xml', 'rId3': 'slide|slides/slide3.xml'}),
    'ppt/slideMasters/slideMaster1.xml':
        '<p:sldMaster $_ns><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill></p:bgPr></p:bg><p:spTree><p:nvGrpSpPr/><p:grpSpPr/></p:spTree></p:cSld>'
        '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2"/><p:txStyles><p:titleStyle><a:lvl1pPr><a:defRPr sz="4000" b="1"/></a:lvl1pPr></p:titleStyle>'
        '<p:bodyStyle><a:lvl1pPr marL="342900" indent="-342900"><a:buFont typeface="Arial"/><a:buChar char="&#8226;"/><a:defRPr sz="2400"/></a:lvl1pPr>'
        '<a:lvl2pPr marL="742950" indent="-285750"><a:buChar char="-"/><a:defRPr sz="2000"/></a:lvl2pPr></p:bodyStyle></p:txStyles></p:sldMaster>',
    'ppt/slideMasters/_rels/slideMaster1.xml.rels': _rels({'rId1': 'theme|../theme/theme1.xml'}),
    'ppt/theme/theme1.xml':
        '<a:theme $_ns><a:themeElements><a:clrScheme name="x"><a:dk1><a:srgbClr val="000000"/></a:dk1><a:lt1><a:srgbClr val="FFFFFF"/></a:lt1><a:dk2><a:srgbClr val="1F3864"/></a:dk2><a:lt2><a:srgbClr val="EEEEEE"/></a:lt2><a:accent1><a:srgbClr val="4472C4"/></a:accent1></a:clrScheme></a:themeElements></a:theme>',
    'ppt/slideLayouts/slideLayout1.xml': '<p:sldLayout $_ns><p:cSld><p:spTree><p:nvGrpSpPr/><p:grpSpPr/>'
        '<p:sp><p:nvSpPr><p:cNvPr id="2" name="t"/><p:cNvSpPr/><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:spPr><a:xfrm><a:off x="838200" y="365125"/><a:ext cx="10515600" cy="1325563"/></a:xfrm></p:spPr></p:sp>'
        '<p:sp><p:nvSpPr><p:cNvPr id="3" name="b"/><p:cNvSpPr/><p:nvPr><p:ph idx="1"/></p:nvPr></p:nvSpPr><p:spPr><a:xfrm><a:off x="838200" y="1825625"/><a:ext cx="10515600" cy="4351338"/></a:xfrm></p:spPr></p:sp>'
        '</p:spTree></p:cSld></p:sldLayout>',
    'ppt/slideLayouts/_rels/slideLayout1.xml.rels': _rels({'rId1': 'slideMaster|../slideMasters/slideMaster1.xml'}),
    'ppt/slides/slide1.xml': _slide('${_title('Lecture One: Sorting')}'
        '<p:sp><p:nvSpPr><p:cNvPr id="3" name="body"/><p:cNvSpPr/><p:nvPr><p:ph idx="1"/></p:nvPr></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:p><a:r><a:rPr b="1"/><a:t>Bubble sort is quadratic</a:t></a:r></a:p>'
        '<a:p><a:pPr lvl="1"/><a:r><a:rPr i="1"><a:solidFill><a:srgbClr val="C00000"/></a:solidFill></a:rPr><a:t>Merge sort splits in halves</a:t></a:r></a:p></p:txBody></p:sp>'
        '<p:sp><p:nvSpPr><p:cNvPr id="4" name="box"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="1000000" y="5500000"/><a:ext cx="3000000" cy="600000"/></a:xfrm><a:prstGeom prst="roundRect"/><a:solidFill><a:schemeClr val="accent1"/></a:solidFill></p:spPr><p:txBody><a:bodyPr anchor="ctr"/><a:p><a:r><a:rPr sz="1800"/><a:t>Remember Θ(n log n)</a:t></a:r></a:p></p:txBody></p:sp>'),
    'ppt/slides/_rels/slide1.xml.rels': _rels({'rId1': 'slideLayout|../slideLayouts/slideLayout1.xml', if (notes) 'rId2': 'notesSlide|../notesSlides/notesSlide1.xml'}),
    if (notes) 'ppt/notesSlides/notesSlide1.xml': _notes('Mention stability first|Then the exam question'),
    'ppt/slides/slide2.xml': _slide('<p:pic><p:nvPicPr><p:cNvPr id="5" name="Pic" descr="a red box"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="rId2"/></p:blipFill>'
        '<p:spPr><a:xfrm><a:off x="1000000" y="1000000"/><a:ext cx="4000000" cy="2000000"/></a:xfrm></p:spPr></p:pic>'
        '<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="6" name="Chart 5" descr="Sales chart"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr><p:xfrm><a:off x="6000000" y="1000000"/><a:ext cx="4000000" cy="2000000"/></p:xfrm>'
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/chart"/></a:graphic></p:graphicFrame>'
        '<p:cxnSp><p:nvCxnSpPr><p:cNvPr id="7" name="line"/><p:cNvCxnSpPr/><p:nvPr/></p:nvCxnSpPr><p:spPr><a:xfrm><a:off x="1000000" y="4000000"/><a:ext cx="5000000" cy="0"/></a:xfrm><a:prstGeom prst="line"/><a:ln w="19050"><a:solidFill><a:srgbClr val="0000FF"/></a:solidFill></a:ln></p:spPr></p:cxnSp>'),
    'ppt/slides/_rels/slide2.xml.rels': _rels({'rId1': 'slideLayout|../slideLayouts/slideLayout1.xml', 'rId2': 'image|../media/image1.png'}),
    'ppt/media/image1.png': png,
    'ppt/slides/slide3.xml': _slide('<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id="8" name="Table"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr><p:xfrm><a:off x="1000000" y="1000000"/><a:ext cx="8000000" cy="1200000"/></p:xfrm>'
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table"><a:tbl><a:tblGrid><a:gridCol w="4000000"/><a:gridCol w="4000000"/></a:tblGrid>'
        '<a:tr h="600000">${_cell('Algorithm', bold: true)}${_cell('Worst case')}</a:tr><a:tr h="600000">${_cell('Quicksort')}${_cell('quadratic')}</a:tr>'
        '</a:tbl></a:graphicData></a:graphic></p:graphicFrame>'),
    'ppt/slides/_rels/slide3.xml.rels': _rels({'rId1': 'slideLayout|../slideLayouts/slideLayout1.xml', if (notes) 'rId2': 'notesSlide|../notesSlides/notesSlide3.xml'}),
    if (notes) 'ppt/notesSlides/notesSlide3.xml': _notes('Pivot choice matters'),
  });
}

Future<List<String>> _pageTexts(Uint8List pdf) async {
  final doc = await PdfDocument.openData(pdf);
  try {
    return [for (final page in doc.pages) (await page.loadText())?.fullText ?? ''];
  } finally {
    await doc.dispose();
  }
}

void main() {
  setUpAll(AppDatabase.initFfi);
  final pdfium = pdfiumLibrary();
  if (pdfium.existsSync()) Pdfrx.pdfiumModulePath = pdfium.absolute.path;
  final skip = !pdfium.existsSync();

  test('slides become pages of the slide size with their text as real text', skip: skip, () async {
    final r = await pptxToPdf(_deck(), _fonts());
    expect(r.slides, 3);
    expect(r.notesPage, isTrue);
    final doc = await PdfDocument.openData(r.pdf);
    try {
      expect(doc.pages.length, 4); // three slides and the page for the notes
      expect(doc.pages[0].width / doc.pages[0].height, closeTo(16 / 9, 0.01));
      expect(doc.pages[0].width, closeTo(960, 0.5));
    } finally {
      await doc.dispose();
    }
    final texts = await _pageTexts(r.pdf);
    expect(texts[0], contains('Lecture One: Sorting'));
    expect(texts[0], contains('Bubble sort is quadratic'));
    expect(texts[0], contains('Merge sort splits in halves'));
    expect(texts[0], contains('Remember Θ(n log n)'));
    expect(texts[1], contains('Sales chart')); // what stands in the place of the chart
    expect(texts[2], contains('Algorithm'));
    expect(texts[2], contains('quadratic'));
    expect(r.titles[0], 'Lecture One: Sorting');
    expect(r.notes, ['Mention stability first\n\nThen the exam question', '', 'Pivot choice matters']);
    expect(r.skipped['chart'], 1);
  });

  test('the title takes its place from the layout', skip: skip, () async {
    final r = await pptxToPdf(_deck(), _fonts());
    final doc = await PdfDocument.openData(r.pdf);
    try {
      final text = (await doc.pages[0].loadText())!;
      final at = text.fullText.indexOf('Lecture');
      final rect = text.charRects[at];
      // layout: x 838200 EMU = 66 pt from the left, y 365125 EMU = 28.75 pt from the top; the page is 540 pt high
      expect(rect.left, closeTo(66 + 7.2, 3));
      expect(540 - rect.top, inInclusiveRange(28, 120));
    } finally {
      await doc.dispose();
    }
  });

  test('a presentation is imported as a PDF note with its notes as the written document', skip: skip, () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath);
    final repo = NoteRepository(db);
    final dir = await Directory.systemTemp.createTemp('pptx_import_');
    addTearDown(() => deleteTree(dir));
    final report = await importPptxFiles(files: [(name: 'Lecture 1.pptx', bytes: _deck())], repository: repo, fonts: _fonts(), pdfDirectory: dir);
    expect(report.failed, isEmpty);
    expect(report.pdfs, 1);
    final note = (await repo.loadNote(report.firstNoteId!))!;
    expect(note.title, 'Lecture 1');
    expect(note.pdfPageCount, 4);
    expect(note.nativePages, {3});
    expect(note.documentPage, 3);
    expect(note.documentText, contains('Slide 1: Lecture One: Sorting'));
    expect(note.documentText, contains('Mention stability first'));
    expect(note.documentText, contains('Slide 3'));
    expect(note.documentText, isNot(contains('Slide 2')));
    expect(report.notices, hasLength(1)); // the chart
    final texts = await _pageTexts(File(note.pdfPath!).readAsBytesSync());
    expect(texts[2], contains('Quicksort'));
  });

  test('a presentation without notes has no extra page', skip: skip, () async {
    final r = await pptxToPdf(_deck(notes: false), _fonts());
    expect(r.notesPage, isFalse);
    expect((await _pageTexts(r.pdf)).length, 3);
  });

  test('broken and hostile files are refused or survived', skip: skip, () async {
    await expectLater(pptxToPdf(Uint8List.fromList(utf8.encode('this is no zip')), _fonts()), throwsFormatException);
    await expectLater(pptxToPdf(_zip({'readme.txt': 'x'}), _fonts()), throwsFormatException);
    await expectLater(pptxToPdf(_zip({'ppt/presentation.xml': '<p:presentation'}), _fonts()), throwsFormatException);
    await expectLater(pptxToPdf(_zip({'ppt/presentation.xml': '<p:presentation xmlns:p="x"/>'}), _fonts()), throwsFormatException);
    // a slide that is not XML stays an empty page, the others are read
    final broken = _zip({
      'ppt/presentation.xml':
          '<p:presentation $_ns><p:sldIdLst><p:sldId id="1" r:id="rId1"/><p:sldId id="2" r:id="rId2"/></p:sldIdLst><p:sldSz cx="-5" cy="99999999999"/></p:presentation>',
      'ppt/_rels/presentation.xml.rels': _rels({'rId1': 'slide|slides/slide1.xml', 'rId2': 'slide|../../../slides/slide2.xml'}),
      'ppt/slides/slide1.xml': '<p:sld><<<',
    });
    final r = await pptxToPdf(broken, _fonts());
    expect(r.slides, 1);
    // (the page is held to the limits of a page)
    final doc = await PdfDocument.openData(r.pdf);
    expect(doc.pages.single.height, 3000);
    await doc.dispose();
  });

  test('a huge amount of text and a deep nesting of groups do not hang', skip: skip, timeout: const Timeout(Duration(minutes: 2)), () async {
    final words = List.filled(20000, 'word').join(' ');
    var groups =
        '<p:sp><p:nvSpPr><p:cNvPr id="2" name="x"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="9000000" cy="900000"/></a:xfrm></p:spPr><p:txBody><a:bodyPr/><a:p><a:r><a:t>$words</a:t></a:r></a:p></p:txBody></p:sp>';
    for (var i = 0; i < 300; i++) {
      groups =
          '<p:grpSp><p:nvGrpSpPr/><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="100" cy="100"/><a:chOff x="0" y="0"/><a:chExt cx="100" cy="100"/></a:xfrm></p:grpSpPr>$groups</p:grpSp>';
    }
    final bytes = _zip({
      'ppt/presentation.xml': '<p:presentation $_ns><p:sldIdLst><p:sldId id="1" r:id="rId1"/></p:sldIdLst></p:presentation>',
      'ppt/_rels/presentation.xml.rels': _rels({'rId1': 'slide|slides/slide1.xml'}),
      'ppt/slides/slide1.xml': _slide(groups),
    });
    final r = await pptxToPdf(bytes, _fonts());
    expect(r.slides, 1);
  });
}
