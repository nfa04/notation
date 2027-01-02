// Store screenshots: starts the real app on Linux with a small made-up demo library and saves PNGs of the key screens.
//   export PATH=$PATH:/home/noel/flutter/bin
//   DIR=$(mktemp -d); BUS=$DIR/bus; dbus-daemon --session --address=unix:path=$BUS --nofork --nopidfile &   # a private, empty session bus
//   XDG_DATA_HOME=$DIR/data SMOKE_DIR=$DIR SMOKE_REPO=$PWD DBUS_SESSION_BUS_ADDRESS=unix:path=$BUS \
//     flutter test integration_test/screenshots_test.dart -d linux          # (xvfb-run -a flutter test ... on a machine with no display)
// Like release_smoke_test.dart it refuses to run unless XDG_DATA_HOME is a folder inside SMOKE_DIR, so the library of the person is never
// touched and never shown. Everything on the pages is made up here: notes, handwriting (mouse strokes), cards and events. No model is downloaded.
// Output (SHOT_OUT, default is the repository folder SMOKE_REPO): website/{desktop,phone}/{light,dark}/<name>.png (every picture, both looks; the look is the platform brightness) and, for the light ones, fastlane/metadata/android/en-US/images/phoneScreenshots/N.png (phone-sized)
// and fastlane/metadata/desktop-screenshots/N.png (desktop-sized). Handwriting: Hershey single-stroke fonts (test/fixtures/hershey_strokes.dart), fed as stylus strokes with pressure. A screen the build does not offer (the graph needs the AI features on) is skipped and logged.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:notes/ai/flashcards.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/card_repository.dart';
import 'package:notes/data/note_repository.dart';
import 'package:notes/main.dart' as app;
import 'package:notation_content/models/page_format.dart';
import 'package:notes/models/pdf_models.dart';
import 'package:notes/screens/review_view.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../test/fixtures/hershey_strokes.dart';

import '../test/pick_mode.dart';

void say(String s) => debugPrint('SHOTS $s');

Future<void> settle(WidgetTester t, [int ms = 500]) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<bool> until(WidgetTester t, Finder f, {int seconds = 20}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 100));
    if (f.evaluate().isNotEmpty) return true;
  }
  return false;
}

Future<bool> tap(WidgetTester t, Finder f, {int wait = 600}) async {
  if (f.evaluate().isEmpty) return false;
  await t.ensureVisible(f.first);
  await t.tap(f.first, warnIfMissed: false);
  await settle(t, wait);
  return true;
}

/// The picture of the whole window: the biggest repaint boundary of the app, drawn at the real pixel size.
Future<void> shoot(WidgetTester t, String file) async {
  await settle(t, 700);
  RenderRepaintBoundary? best;
  var bestArea = 0.0;
  for (final e in find.byType(RepaintBoundary).evaluate()) {
    final r = e.renderObject;
    // (the outermost boundary that covers the window; a page in an editor is a boundary of its own and can be bigger than the window)
    final window = t.view.physicalSize / t.view.devicePixelRatio;
    if (r is RenderRepaintBoundary && r.hasSize && r.size.width >= window.width * 0.95 && r.size.height >= window.height * 0.95) {
      best = r;
      break;
    }
    if (r is RenderRepaintBoundary && r.hasSize && r.size.width * r.size.height > bestArea) {
      best = r;
      bestArea = r.size.width * r.size.height;
    }
  }
  if (best == null) throw StateError('no repaint boundary to take a picture of');
  final target = best;
  final dpr = t.view.devicePixelRatio;
  final image = (await t.runAsync(() => target.toImage(pixelRatio: dpr)))!;
  final bytes = (await t.runAsync(() => image.toByteData(format: ui.ImageByteFormat.png)))!;
  await Directory(p.dirname(file)).create(recursive: true);
  await File(file).writeAsBytes(bytes.buffer.asUint8List());
  say('wrote $file (${image.width} x ${image.height})');
  image.dispose();
}

/// Handwriting from the Hershey single-stroke fonts (test/fixtures/hershey_strokes.dart): a line of text becomes pen strokes with a little
/// wobble in size, baseline and slant, as a hand makes them. [height] is the capital height in pixels; every stroke is a list of points
/// with a pen pressure (light at both ends, heavier in the middle).
class PenStroke {
  final List<Offset> points;
  final List<double> pressures;
  PenStroke(this.points, this.pressures);
}

(double, List<List<Offset>>) _glyph(Map<String, String> font, String c) {
  if (c == 'λ') {
    // (the Hershey fonts have no Greek: a lambda is a long stroke down to the right and a short leg)
    return (520, const [
      [Offset(80, 662), Offset(170, 480), Offset(300, 250), Offset(440, 0)],
      [Offset(244, 362), Offset(170, 170), Offset(80, 0)],
    ]);
  }
  if (c == '−') c = '-';
  final raw = font[c] ?? font['?']!;
  final parts = raw.split('|');
  final strokes = <List<Offset>>[];
  for (final seg in parts[1].split(';')) {
    if (seg.isEmpty) continue;
    final n = [for (final v in seg.split(' ')) double.parse(v)];
    strokes.add([for (var i = 0; i + 1 < n.length; i += 2) Offset(n[i], n[i + 1])]);
  }
  return (double.parse(parts[0]), strokes);
}

List<Offset> _smooth(List<Offset> p) {
  // two rounds of corner cutting, so straight Hershey segments become a rounded pen line
  for (var r = 0; r < 2 && p.length > 2; r++) {
    final q = <Offset>[p.first];
    for (var i = 0; i + 1 < p.length; i++) {
      q.add(Offset.lerp(p[i], p[i + 1], 0.25)!);
      q.add(Offset.lerp(p[i], p[i + 1], 0.75)!);
    }
    q.add(p.last);
    p = q;
  }
  return p;
}

List<Offset> _resample(List<Offset> p, double step) {
  final out = <Offset>[p.first];
  var carry = 0.0;
  for (var i = 0; i + 1 < p.length; i++) {
    final d = (p[i + 1] - p[i]).distance;
    var at = step - carry;
    while (at <= d) {
      out.add(Offset.lerp(p[i], p[i + 1], at / d)!);
      at += step;
    }
    carry = d - (at - step);
  }
  if ((out.last - p.last).distance > 0.5) out.add(p.last);
  return out;
}

List<PenStroke> handwrite(String text, Offset origin, double height, {Map<String, String>? font, int seed = 1, double slant = 0.12, double step = 3.5, bool round = true}) {
  final rnd = math.Random(seed);
  font ??= hersheyRomanSimplex;
  final scale = height / 662;
  var x = 0.0;
  final out = <PenStroke>[];
  final drift = (rnd.nextDouble() - 0.5) * 0.02; // the line runs slightly uphill or downhill
  for (final c in text.characters) {
    final (adv, strokes) = _glyph(font, c);
    final size = scale * (0.95 + rnd.nextDouble() * 0.1);
    final lift = (rnd.nextDouble() - 0.5) * height * 0.06;
    for (final s in strokes) {
      var pts = [for (final o in s) Offset(x + o.dx * size + (o.dy * size) * slant, -o.dy * size + lift)];
      pts = _resample(round ? _smooth(pts) : pts, step);
      final n = pts.length;
      final placed = [for (var i = 0; i < n; i++) origin + Offset(pts[i].dx, pts[i].dy + (x + pts[i].dx) * drift) + Offset((rnd.nextDouble() - 0.5) * 0.7, (rnd.nextDouble() - 0.5) * 0.7)];
      final pressures = [for (var i = 0; i < n; i++) 0.35 + 0.5 * math.sin(math.pi * (n == 1 ? 0.5 : i / (n - 1))) + (rnd.nextDouble() - 0.5) * 0.08];
      out.add(PenStroke(placed, pressures));
    }
    x += adv * size;
  }
  return out;
}

/// A hand-drawn underline or curve through [pts] as a pen stroke.
PenStroke penLine(List<Offset> pts, {double step = 4}) {
  final r = _resample(_smooth(pts), step);
  return PenStroke(r, [for (var i = 0; i < r.length; i++) 0.4 + 0.4 * math.sin(math.pi * i / math.max(1, r.length - 1))]);
}

var _pointerIds = 900;

/// The pen on the page: every stroke goes in as a stylus gesture with its pressure (the way a real pen reaches the app).
Future<void> scribble(WidgetTester t, List<PenStroke> strokes) async {
  for (final s in strokes) {
    final id = _pointerIds++;
    final g = await t.startGesture(s.points.first, pointer: id, kind: PointerDeviceKind.stylus);
    var ms = 0;
    for (var i = 1; i < s.points.length; i++) {
      ms += 8;
      await g.updateWithCustomEvent(PointerMoveEvent(
        timeStamp: Duration(milliseconds: ms),
        pointer: id,
        kind: PointerDeviceKind.stylus,
        position: s.points[i],
        delta: s.points[i] - s.points[i - 1],
        pressure: s.pressures[i],
        pressureMin: 0,
        pressureMax: 1,
      ));
      if (i % 3 == 0) await t.pump(const Duration(milliseconds: 8));
    }
    await g.up();
    await t.pump(const Duration(milliseconds: 40));
  }
}


/// A one-page PDF written here with package:pdf: a title and a few lines of text of our own.
Future<List<int>> demoPdf() async {
  final doc = pw.Document();
  doc.addPage(pw.Page(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(56),
    build: (_) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Text('Problem Sheet 4: Eigenvalues', style: pw.TextStyle(fontSize: 26, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 6),
      pw.Text('Linear Algebra, week 4', style: const pw.TextStyle(fontSize: 13, color: PdfColors.grey700)),
      pw.SizedBox(height: 28),
      pw.Text('1. Every square matrix has at least one eigenvalue over the complex numbers.', style: const pw.TextStyle(fontSize: 13)),
      pw.SizedBox(height: 14),
      pw.Text('2. Find the eigenvalues of A = [[2, 1], [1, 2]] from its characteristic polynomial.', style: const pw.TextStyle(fontSize: 13)),
      pw.SizedBox(height: 14),
      pw.Text('3. Show that the trace of a matrix is the sum of its eigenvalues.', style: const pw.TextStyle(fontSize: 13)),
      pw.SizedBox(height: 14),
      pw.Text('4. Is every symmetric matrix diagonalisable? Give a reason.', style: const pw.TextStyle(fontSize: 13)),
    ]),
  ));
  return doc.save();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('store screenshots', (t) async {
    final root = Platform.environment['SMOKE_DIR'] ?? '';
    final repoDir = Platform.environment['SHOT_OUT'] ?? Platform.environment['SMOKE_REPO'] ?? Directory.current.path;
    final xdg = Platform.environment['XDG_DATA_HOME'] ?? '';
    if (root.isEmpty || !xdg.startsWith(root)) throw StateError('Refusing to run: XDG_DATA_HOME ($xdg) must be inside SMOKE_DIR ($root).');
    final data = await getApplicationSupportDirectory();
    if (!p.isWithin(root, data.path)) throw StateError('Refusing to run: the data directory ${data.path} is not inside $root.');
    if (File(p.join(data.path, 'notes.db')).existsSync()) throw StateError('The demo directory is not empty; delete it first.');
    final phoneDir = p.join(repoDir, 'fastlane', 'metadata', 'android', 'en-US', 'images', 'phoneScreenshots');
    final desktopDir = p.join(repoDir, 'fastlane', 'metadata', 'desktop-screenshots');
    final websiteDir = p.join(repoDir, 'website');

    final binderOnError = FlutterError.onError;
    app.main();
    while (identical(FlutterError.onError, binderOnError)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    // (the app's own handler is replaced by one that logs: an error of the app is not an error of the test)
    FlutterError.onError = (d) => say('FLUTTERERROR ${d.exceptionAsString()}\n${d.stack.toString().split('\n').take(10).join('\n')}');
    t.view.physicalSize = const Size(1600, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);

    expect(await until(t, find.byKey(const ValueKey('intro')), seconds: 90), isTrue, reason: 'the intro');
    final repo = NoteRepository(await AppDatabase.open());
    await tap(t, find.byKey(const ValueKey('intro-skip')), wait: 1500);
    expect(await until(t, find.byKey(const ValueKey('new-note'))), isTrue);

    // the demo library: folders with notes, cards for the first note
    final folder = await repo.createFolder('Linear Algebra');
    Future<String> documentNote(String title, String folderId, String text) async {
      final id = await repo.createNote(title: title, folderId: folderId);
      final n = (await repo.loadNote(id))!;
      n.documentText = text;
      await repo.saveNote(n);
      return id;
    }

    const texts = {
      'Reading': ('Reading: overview', '# Reading this term\n\n- One chapter a week, notes on the same day\n- Write down one question for every chapter\n- Compare the notes with the lecture on Friday\n'),
      'Thesis': ('Thesis: overview', '# Thesis plan\n\n**Question:** how do small errors grow in long calculations?\n\n1. Read the background\n2. Set up the experiments\n3. Write the methods chapter\n4. Discuss the results\n'),
      'Physics II': ('Physics II: overview', '# Physics II\n\nWaves, light and the start of quantum physics.\n\n'
          r'$$E = h f$$'
          '\n\n- Interference and diffraction\n- The photoelectric effect\n- Matter waves\n'),
      'Algorithms': ('Algorithms: overview', '# Algorithms\n\n- **Sorting:** merge sort, quicksort, heaps\n- **Graphs:** breadth first, depth first, shortest paths\n- **Design:** divide and conquer, greedy, dynamic programming\n'),
    };
    final lecture = await documentNote('Lecture 3: Eigenvalues', folder, '# Lecture 3: Eigenvalues\n\nA matrix turns and stretches vectors. Some keep their direction:\n\n'
        r'$$A v = \lambda v$$'
        '\n\nHere *v* is an **eigenvector** and λ its **eigenvalue**.\n');
    await documentNote('Lecture 2: Matrices', folder, '# Lecture 2: Matrices\n\n- A matrix is a linear map written down in numbers\n- Multiplying matrices means doing one map after the other\n- The order matters: *AB* is not *BA* in general\n');
    await documentNote('Reading list', folder, '# Reading list\n\n1. Vectors and spaces\n2. Linear maps\n3. Determinants\n4. Eigenvalues and eigenvectors\n');
    for (final name in ['Algorithms', 'Physics II', 'Thesis', 'Reading']) {
      final (title, text) = texts[name]!;
      await documentNote(title, await repo.createFolder(name), text);
    }
    final db = await AppDatabase.open();
    final cards = CardRepository(db, settings: repo.settings);
    await cards.addAll(lecture, [
      const Flashcard('What is an eigenvector?', 'A vector that a matrix only stretches: Av = λv.'),
      const Flashcard('How do you find eigenvalues?', 'Solve det(A − λI) = 0.'),
      Flashcard.cloze('The {{c1::determinant}} of a triangular matrix is the product of its {{c2::diagonal}}.', 1),
    ]);

    // a written (document) note: heading, paragraph, bullets and a formula block
    const docTitle = 'Eigenvalues in short';
    final docId = await repo.createNote(title: docTitle, folderId: folder);
    final docNote = (await repo.loadNote(docId))!;
    docNote.documentText = '# Eigenvalues in short\n\n'
        'An **eigenvector** of a matrix keeps its direction when the matrix acts on it; it is only stretched by the **eigenvalue**.\n\n'
        '- Eigenvalues solve the characteristic equation\n'
        '- The trace is the sum of the eigenvalues\n'
        '- The determinant is their product\n\n'
        r'$$\det(A - \lambda I) = 0$$'
        '\n\nFor a symmetric matrix all eigenvalues are real.\n';
    await repo.saveNote(docNote);

    // a note with an imported PDF and a highlight on it (the ink is written in the editor below)
    const pdfTitle = 'Problem Sheet 4';
    final pdfBytes = await demoPdf();
    final pdfDir = await Directory(p.join(data.path, 'pdfs')).create(recursive: true);
    final pdfFile = File(p.join(pdfDir.path, 'problem_sheet_4.pdf'));
    await pdfFile.writeAsBytes(pdfBytes, flush: true);
    final pdfId = await repo.createNote(title: pdfTitle, folderId: folder);
    final pdfNote = (await repo.loadNote(pdfId))!;
    pdfNote.pdfName = 'problem_sheet_4.pdf';
    pdfNote.pdfPath = pdfFile.path;
    pdfNote.pdfSha256 = sha256.convert(pdfBytes).toString();
    pdfNote.pdfPageCount = 1;
    const k = basePageWidth / 595.28; // (page pixels per PDF point)
    pdfNote.highlights[0] = [
      PdfHighlight(rect: Rect.fromLTRB(56 * k, 134 * k, 511 * k, 152 * k), color: const Color(0x66FFEB3B)),
    ];
    await repo.saveNote(pdfNote);

    // where each picture goes: the store folders hold the light ones in the old order, the website gets all of them
    const storeOrder = ['dashboard', 'note-ink', 'calendar', 'review-question', 'review-answer', 'settings', 'document', 'pdf', 'folders'];
    var dark = false, phone = false;
    final written = <String>[];
    Future<void> screen(String name) async {
      final size = phone ? 'phone' : 'desktop';
      await shoot(t, p.join(websiteDir, size, dark ? 'dark' : 'light', '$name.png'));
      if (!dark) {
        final n = storeOrder.indexOf(name) + 1;
        await shoot(t, p.join(phone ? phoneDir : desktopDir, '$n.png'));
      }
      written.add('$size ${dark ? 'dark' : 'light'} $name');
      say('$name -> $size ${dark ? 'dark' : 'light'}');
    }

    Future<void> goTo(int id) async {
      // (a phone has no sidebar: its menu button opens the drawer that holds the same entries)
      if (find.byKey(ValueKey('nav-$id')).evaluate().isEmpty) await tap(t, find.byKey(const ValueKey('phone-menu')), wait: 800);
      if (!await tap(t, find.byKey(ValueKey('nav-$id')), wait: 1200)) say('nav-$id is not in the menu');
    }

    Future<void> closeNote(String id) async {
      if (phone) {
        await t.binding.handlePopRoute(); // (the system back gesture closes the open note on a phone)
        await settle(t, 1000);
      } else {
        await tap(t, find.byKey(ValueKey('tab-close-$id')), wait: 1000);
      }
    }

    /// Scrolls the biggest list on screen back to its top (finding a note may have scrolled it).
    Future<void> toTop() async {
      final lists = find.byType(Scrollable).evaluate().where((e) => (e.renderObject as RenderBox).size.height > 300);
      if (lists.isEmpty) return;
      await t.drag(find.byWidget(lists.first.widget).first, const Offset(0, 4000), warnIfMissed: false);
      await settle(t, 500);
    }

    /// Opens a note from the dashboard by its title and waits for its page.
    Future<bool> openNote(String title) async {
      // (the dashboard shows the latest notes; the Folders place lists all of them, and a list builds only what is on screen: scroll to it)
      for (final place in [0, 1]) {
        await goTo(place);
        final f = find.text(title);
        for (var i = 0; i < 6 && f.evaluate().isEmpty; i++) {
          final lists = find.byType(Scrollable).evaluate().where((e) => (e.renderObject as RenderBox).size.height > 300);
          if (lists.isEmpty) break;
          await t.drag(find.byWidget(lists.first.widget).first, const Offset(0, -400), warnIfMissed: false);
          await settle(t, 300);
        }
        if (f.evaluate().isEmpty) continue;
        await tap(t, f, wait: 1500);
        final ok = await until(t, find.byKey(const ValueKey('page-0')), seconds: 20);
        await settle(t, 1500);
        return ok;
      }
      say('no place lists "$title"');
      return false;
    }

    var inked = false; // (the strokes are written once, on the first pass; later passes show the same notes)
    for (final d in [false, true]) {
      dark = d;
      t.platformDispatcher.platformBrightnessTestValue = d ? Brightness.dark : Brightness.light;
      await settle(t, 800);
      for (final ph in [false, true]) {
        phone = ph;
        // (a phone picture is one of a phone: without the hints for a keyboard that a computer shows)
        debugDefaultTargetPlatformOverride = ph ? TargetPlatform.android : null;
        if (phone) {
          t.view.physicalSize = const Size(1080, 2160);
          t.view.devicePixelRatio = 3.0;
        } else {
          t.view.physicalSize = const Size(1600, 1000);
          t.view.devicePixelRatio = 1.0;
        }
        await settle(t, 1200);
        say('pass: ${phone ? 'phone' : 'desktop'} ${dark ? 'dark' : 'light'}');
        // a note with ink: written once with the pen on a new note, shown on every later pass
        try {
          if (!inked) {
            await goTo(0);
            say('opening the note');
            await tap(t, find.byKey(const ValueKey('new-note')), wait: 1500);
            if (await until(t, find.byKey(const ValueKey('page-0')), seconds: 15)) {
              await pickMode(t, 'Draw', settle: () => settle(t));
              final page = find.byKey(const ValueKey('page-0'));
              final tl = t.getTopLeft(page);
              final w = t.getSize(page).width;
              final h = w * 0.05;
              await scribble(t, [
                ...handwrite('Lecture 4 — Eigenvalues', tl + Offset(w * 0.08, w * 0.14), h, font: hersheyScriptSimplex, seed: 3, slant: 0.0),
                penLine([tl + Offset(w * 0.08, w * 0.165), tl + Offset(w * 0.45, w * 0.172), tl + Offset(w * 0.78, w * 0.163)]),
                ...handwrite('Av = λv', tl + Offset(w * 0.08, w * 0.27), h * 1.05, seed: 5),
                ...handwrite('det(A − λI) = 0', tl + Offset(w * 0.08, w * 0.37), h * 1.05, seed: 7),
                ...handwrite('λ = 2 or λ = 3', tl + Offset(w * 0.08, w * 0.47), h, font: hersheyScriptSimplex, seed: 9, slant: 0.0),
              ]);
              await settle(t, 1500);
              await t.enterText(find.descendant(of: find.byType(AppBar), matching: find.byType(TextField)).first, 'Lecture 4');
              await settle(t, 1500);
              final id = (await repo.listNotes()).firstWhere((n) => n.title == 'Lecture 4').id;
              await closeNote(id);
            } else {
              say('the note did not open: no note picture');
            }
          }
        } catch (e, s) {
          say('the note picture failed: $e | ${s.toString().split('\n').take(6).join(' | ')}');
        }
        {
          if (await openNote('Lecture 4')) {
            await screen('note-ink');
            await closeNote((await repo.listNotes()).firstWhere((n) => n.title == 'Lecture 4').id);
          }
        }

        // the written document
        try {
          if (await openNote(docTitle)) {
            await settle(t, 1000);
            await screen('document');
            await closeNote(docId);
          } else {
            say('the document did not open');
          }
        } catch (e, s) {
          say('the document picture failed: $e | ${s.toString().split('\n').take(6).join(' | ')}');
        }

        // the PDF with a highlight and ink
        try {
          if (await openNote(pdfTitle)) {
            if (!inked) {
              await pickMode(t, 'Draw', settle: () => settle(t));
              final page = find.byKey(const ValueKey('page-0'));
              final tl = t.getTopLeft(page);
              final w = t.getSize(page).width;
              final h = w * 0.04;
              await scribble(t, [
                ...handwrite('λ = 3, 1', tl + Offset(w * 0.62, w * 0.50), h, font: hersheyScriptSimplex, seed: 11, slant: 0.0),
                ...handwrite('use the trace!', tl + Offset(w * 0.18, w * 0.64), h, seed: 13),
                penLine([tl + Offset(w * 0.18, w * 0.665), tl + Offset(w * 0.40, w * 0.672), tl + Offset(w * 0.62, w * 0.664)]),
              ]);
              await settle(t, 1500);
            }
            await screen('pdf');
            await closeNote(pdfId);
          } else {
            say('the PDF note did not open');
          }
        } catch (e, s) {
          say('the PDF picture failed: $e | ${s.toString().split('\n').take(6).join(' | ')}');
        }
        inked = true;

        await goTo(1); // (the dashboard was built before the demo notes were made; leaving it and coming back lists them)
        await goTo(0);
        await toTop();
        await settle(t, 2500); // (the small pictures of the pages are made after the list is built)
        await screen('dashboard');
        // the folders place: on a phone it has the strip of folders above the notes
        await goTo(1);
        await toTop();
        await settle(t, 1500);
        await screen('folders');


        await goTo(2);
        if (!phone && !dark && await tap(t, find.byKey(const ValueKey('new-event')), wait: 800)) {
          await t.enterText(find.byKey(const ValueKey('event-title')), 'Study group');
          await tap(t, find.byKey(const ValueKey('event-save')), wait: 1200);
        }
        await screen('calendar');
        // the flashcards: the review screen of the made-up cards, put on top of the app and taken away again
        await goTo(10);
        final nav = Navigator.of(t.element(find.byType(Scaffold).first));
        unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => ReviewScreen(cards: cards, source: lecture))));
        if (await until(t, find.byKey(const ValueKey('flashcard-flip')), seconds: 15)) {
          await settle(t, 600);
          await screen('review-question');
          await tap(t, find.byKey(const ValueKey('flashcard-flip')), wait: 800);
          await screen('review-answer');
        } else {
          say('the review screen did not show a card');
        }
        nav.pop();
        await settle(t, 800);
        await goTo(5);
        await screen('settings');
      }
    }
    debugDefaultTargetPlatformOverride = null;
    say('done: ${written.length} pictures: ${written.join(', ')}');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
