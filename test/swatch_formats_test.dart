import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/palette/swatch_formats.dart';
import 'package:notes/screens/palette_library_dialog.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Builds .ase bytes by hand: big-endian, as Adobe writes them.
class _Ase {
  final _b = BytesBuilder();
  int blocks = 0;

  static List<int> u16(int v) => [(v >> 8) & 255, v & 255];
  static List<int> u32(int v) => [(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255];
  static List<int> f32(double v) => (ByteData(4)..setFloat32(0, v)).buffer.asUint8List();
  static List<int> name(String s) => [...u16(s.length + 1), for (final c in s.codeUnits) ...u16(c), 0, 0];

  void _block(int type, List<int> body) {
    _b.add(u16(type));
    _b.add(u32(body.length));
    _b.add(body);
    blocks++;
  }

  void groupStart(String n) => _block(0xC001, name(n));
  void groupEnd() => _block(0xC002, []);
  void colour(String n, String model, List<double> v, {int kind = 2}) => _block(0x0001, [...name(n), ...model.codeUnits, for (final x in v) ...f32(x), ...u16(kind)]);

  Uint8List build({int? count}) => Uint8List.fromList([...'ASEF'.codeUnits, ...u16(1), ...u16(0), ...u32(count ?? blocks), ..._b.toBytes()]);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  group('.ase', () {
    test('RGB, Gray, CMYK and LAB colours, with their names', () {
      final a = _Ase()
        ..colour('Red', 'RGB ', [1, 0, 0])
        ..colour('Mid', 'Gray', [0.5])
        ..colour('Black', 'CMYK', [0, 0, 0, 1])
        ..colour('Cyan', 'CMYK', [1, 0, 0, 0])
        ..colour('White', 'LAB ', [1, 0, 0])
        ..colour('Dark', 'LAB ', [0, 0, 0]);
      final p = parseAse(a.build(), fallbackName: 'Mine');
      expect(p.name, 'Mine');
      expect(p.swatches.map((s) => s.name), ['Red', 'Mid', 'Black', 'Cyan', 'White', 'Dark']);
      expect(p.swatches[0].argb, 0xFFFF0000);
      expect(p.swatches[1].argb, 0xFF808080);
      expect(p.swatches[2].argb, 0xFF000000);
      expect(p.swatches[3].argb, 0xFF00FFFF);
      // LAB white and black come out white and black (the white point is D50, so a little rounding is allowed)
      for (final ch in [16, 8, 0]) {
        expect((p.swatches[4].argb >> ch) & 255, inInclusiveRange(253, 255));
        expect((p.swatches[5].argb >> ch) & 255, inInclusiveRange(0, 2));
      }
    });

    test('LAB: a positive a is red-ish, a negative b is blue-ish', () {
      final red = labToArgb(50, 60, 40), blue = labToArgb(50, 0, -60);
      expect((red >> 16) & 255, greaterThan((red >> 8) & 255));
      expect(blue & 255, greaterThan((blue >> 16) & 255));
    });

    test('groups keep their colours together, and a single named group names the palette', () {
      final a = _Ase()
        ..colour('Loose', 'RGB ', [0, 0, 1])
        ..groupStart('Autumn')
        ..colour('Rust', 'RGB ', [0.7, 0.3, 0.1])
        ..colour('Gold', 'RGB ', [1, 0.8, 0])
        ..groupEnd();
      final p = parseAse(a.build());
      expect(p.groups.map((g) => g.name), ['', 'Autumn']);
      expect(p.groups[1].swatches.map((s) => s.name), ['Rust', 'Gold']);
      expect(p.swatches, hasLength(3));
      expect(p.name, 'Autumn');
    });

    test('a block of a kind it does not know is skipped', () {
      final a = _Ase()
        .._block(0x0777, [1, 2, 3])
        ..colour('Red', 'RGB ', [1, 0, 0]);
      expect(parseAse(a.build()).swatches.single.name, 'Red');
    });

    test('bad and short files are rejected with a SwatchFormatException, never anything else', () {
      final good = (_Ase()..colour('Red', 'RGB ', [1, 0, 0])).build();
      expect(() => parseAse(Uint8List(0)), throwsA(isA<SwatchFormatException>()));
      expect(() => parseAse(Uint8List.fromList(utf8.encode('GIMP Palette'))), throwsA(isA<SwatchFormatException>()));
      expect(() => parseAse(Uint8List.fromList('ASEF'.codeUnits)), throwsA(isA<SwatchFormatException>()));
      expect(() => parseAse((_Ase()).build()), throwsA(isA<SwatchFormatException>()), reason: 'no colours');
      expect(() => parseAse((_Ase()..colour('x', 'XYZ ', [1, 1, 1])).build()), throwsA(isA<SwatchFormatException>()));
      expect(() => parseAse((_Ase()..colour('x', 'RGB ', [1, 0, 0])).build(count: 5)), throwsA(isA<SwatchFormatException>()), reason: 'more blocks than there are');
      // cut at every length: always the one exception type
      for (var n = 0; n < good.length; n++) {
        try {
          parseAse(Uint8List.sublistView(good, 0, n));
          fail('cut at $n was taken');
        } on SwatchFormatException {
          // fine
        }
      }
      // a colour block that claims fewer bytes than its model needs
      final short = _Ase().._block(0x0001, [..._Ase.name('x'), ...'RGB '.codeUnits, ..._Ase.f32(1)]);
      expect(() => parseAse(short.build()), throwsA(isA<SwatchFormatException>()));
    });

    test('NaN and out of range numbers stay inside 0..255', () {
      final p = parseAse((_Ase()..colour('x', 'RGB ', [double.nan, 5, -3])).build());
      expect(p.swatches.single.argb, 0xFF00FF00);
    });
  });

  group('.gpl', () {
    const text = 'GIMP Palette\nName: Sunset\nColumns: 4\n# a comment\n255   0   0  Red\n  0 128 255\tSky blue\n10 20 30\n\nnot a row\n300 0 0 Too big\n';

    test('name, rows with and without names, comments and bad rows', () {
      final p = parseGpl(text);
      expect(p.name, 'Sunset');
      expect(p.swatches, const [Swatch('Red', 0xFFFF0000), Swatch('Sky blue', 0xFF0080FF), Swatch('', 0xFF0A141E)]);
    });

    test('Windows line ends and a byte order mark', () {
      final p = parseGpl('\uFEFFGIMP Palette\r\nName: W\r\n1 2 3 One\r\n', fallbackName: 'x');
      expect(p.name, 'W');
      expect(p.swatches.single, const Swatch('One', 0xFF010203));
    });

    test('bad files are rejected', () {
      expect(() => parseGpl(''), throwsA(isA<SwatchFormatException>()));
      expect(() => parseGpl('1 2 3 a\n'), throwsA(isA<SwatchFormatException>()));
      expect(() => parseGpl('GIMP Palette\nName: Empty\n'), throwsA(isA<SwatchFormatException>()));
    });

    test('writing and reading again gives the palette back', () {
      final p = parseGpl(text);
      final q = parseGpl(writeGpl(p));
      expect(q.name, p.name);
      expect(q.swatches.map((s) => s.argb), p.swatches.map((s) => s.argb));
    });
  });

  group('tryParseSwatches', () {
    test('tells the formats apart by content and names the palette after the file', () {
      final ase = (_Ase()..colour('Red', 'RGB ', [1, 0, 0])).build();
      expect(tryParseSwatches(ase, fileName: 'brand.ase')!.name, 'brand');
      expect(tryParseSwatches(Uint8List.fromList(utf8.encode('GIMP Palette\n1 2 3 a\n')), fileName: 'x.gpl')!.name, 'x');
      expect(tryParseSwatches(Uint8List.fromList([1, 2, 3])), isNull);
      expect(tryParseSwatches(Uint8List.sublistView(ase, 0, 20)), isNull);
    });
  });

  group('import', () {
    test('a file becomes a named palette that is kept, and one of the same name is replaced', () async {
      final db = await AppDatabase.open(path: inMemoryDatabasePath);
      final repo = NoteRepository(db);
      final palettes = await repo.settings.palettes();
      expect(palettes, isEmpty);
      final p = importPaletteInto(palettes, Uint8List.fromList(utf8.encode('GIMP Palette\nName: Sunset\n255 0 0 Red\n0 0 255 Blue\n')), 'sunset.gpl');
      expect(p!.name, 'Sunset');
      expect(importPaletteInto(palettes, Uint8List.fromList([9, 9]), 'junk.bin'), isNull);
      await repo.settings.setPalettes(palettes);

      final again = await repo.settings.palettes();
      expect(again.single.name, 'Sunset');
      expect(again.single.swatches.map((s) => Color(s.argb)), [const Color(0xFFFF0000), const Color(0xFF0000FF)]);

      importPaletteInto(again, Uint8List.fromList(utf8.encode('GIMP Palette\nName: Sunset\n1 1 1 Grey\n')), 'sunset.gpl');
      expect(again, hasLength(1));
      expect(again.single.swatches.single.name, 'Grey');
      await db.close();
    });
  });
}
