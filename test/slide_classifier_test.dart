import 'package:flutter_test/flutter_test.dart';
import 'package:notes/coach/slide_classifier.dart';
import 'package:notes/review/study_material.dart';

String _words(int count, [String word = 'concept']) => List.filled(count, word).join(' ');

void main() {
  test('pages nothing can be read from (a scan) count as pages to study, not as nothing', () {
    final scanned = unitsFromPages('n', 10, pagesPerUnit: 10, pageTexts: List.filled(10, ''));
    expect(scanned.single.minutes, unitsFromPages('n', 10, pagesPerUnit: 10).single.minutes);
  });

  group('classifySlide', () {
    test('classifies thin slides unless visuals are present', () {
      final thin = classifySlide('Diagram only', page: 5, totalPages: 20);
      expect(thin.kind, SlideKind.thin);
      expect(thin.important, isFalse);
      expect(thin.wordCount, 2);

      final withVisuals = classifySlide('Diagram only', page: 5, totalPages: 20, hasVisuals: true);
      expect(withVisuals.kind, isNot(SlideKind.thin));
      expect(withVisuals.kind, SlideKind.core);
    });

    test('classifies closing slides across EN, DE, FR, ES, IT', () {
      final refs = [
        'References\n${_words(80, 'Smith')}',
        'Literaturverzeichnis\n${_words(60, 'Muller')}',
        'Bibliographie\n${_words(50, 'Dupont')}',
        'Bibliografía\n${_words(50, 'Garcia')}',
        'Fonti\n${_words(40, 'Rossi')}',
        'Further Reading\nBishop PRML and Goodfellow Deep Learning textbook chapters one through five',
      ];
      for (final text in refs) {
        final c = classifySlide(text, page: 30, totalPages: 32);
        expect(c.kind, SlideKind.closing, reason: text);
        expect(c.reason, 'References');
        expect(c.important, isFalse);
      }

      final closings = [
        'Questions?\nPlease reach out during office hours next week.',
        'Any questions?\nThank you for your attention during today’s lecture.',
        'Fragen?\nVielen Dank für Ihre Aufmerksamkeit in dieser Vorlesung!',
        'Merci beaucoup pour votre attention et bonne continuation à tous!',
        'Muchas gracias por su atención durante la presentación de hoy.',
        'Grazie mille per la vostra attenzione durante questa lezione di fisica.',
        'Contact\nProf. Ada Lovelace\nDepartment of Mathematics and Computer Science',
        'Impressum\nCopyright 2026 University Press. All rights reserved worldwide.',
      ];
      for (final text in closings) {
        final c = classifySlide(text, page: 31, totalPages: 32);
        expect(c.kind, SlideKind.closing, reason: text);
        expect(c.reason, 'Closing slide');
        expect(c.important, isFalse);
      }
    });

    test('classifies outline slides across EN, DE, FR, ES, IT', () {
      final outlines = [
        'Outline\n1. Introduction\n2. Probability Basics\n3. Bayes Theorem\n4. Summary',
        'Learning Objectives\nBy the end of this lecture you will derive key identities.',
        'Gliederung\n1. Grundlagen\n2. Modelle\n3. Anwendungen in der Praxis',
        'Inhaltsverzeichnis\n1. Einleitung\n2. Theorie\n3. Beispiele und Übungen',
        'Übersicht\n1. Einführung\n2. Methoden\n3. Ergebnisse und Diskussion',
        'Sommaire\n1. Introduction générale\n2. Définitions principales\n3. Exercices pratiques',
        'Índice\n1. Introducción\n2. Conceptos básicos\n3. Aplicaciones y ejemplos',
        'Indice\n1. Introduzione\n2. Definizioni principali\n3. Esempi pratici',
        "Today's topics\nTrees, graphs, shortest paths, and dynamic programming basics.",
      ];
      for (final text in outlines) {
        final c = classifySlide(text, page: 1, totalPages: 30);
        expect(c.kind, SlideKind.outline, reason: text);
        expect(c.important, isFalse);
      }
    });

    test('classifies title slides on page 0 or page 1 of longer decks, unless long sentence', () {
      const titleText = 'Linear Algebra I\nVector Spaces and Eigenvalues\nDr. Ada Lovelace, Fall 2026';
      expect(classifySlide(titleText, page: 0, totalPages: 20).kind, SlideKind.title);
      expect(classifySlide(titleText, page: 1, totalPages: 20).kind, SlideKind.title);
      expect(classifySlide(titleText, page: 1, totalPages: 4).kind, isNot(SlideKind.title));
      expect(classifySlide(titleText, page: 5, totalPages: 20).kind, isNot(SlideKind.title));

      const coreWithSentence =
          'This theorem establishes that every finite dimensional vector space admits an orthonormal basis under any inner product.';
      expect(classifySlide(coreWithSentence, page: 0, totalPages: 20).kind, SlideKind.core);
    });

    test('classifies section dividers in multiple languages', () {
      final dividers = [
        'Part 2\nEigenvalues and Eigenvectors\nDiagonalization of square matrices',
        'Kapitel 3: Wahrscheinlichkeitstheorie und bedingte Verteilungen im Überblick heute',
        'Chapitre 4: Analyse vectorielle et théorème de Stokes complet',
        'Sección 2: Sistemas lineales y transformaciones geométricas en R3',
        '2. Dynamic Programming and Memoization Strategies for Graph Problems',
        'Unit 5: Gradient Descent Optimization and Convergence Properties',
      ];
      for (final text in dividers) {
        final c = classifySlide(text, page: 10, totalPages: 40);
        expect(c.kind, SlideKind.divider, reason: text);
        expect(c.important, isFalse);
      }

      // Long single-line sentence ending in a period should stay core.
      const statement = 'Every continuous function on a compact interval attains both its maximum and minimum values.';
      expect(classifySlide(statement, page: 10, totalPages: 40).kind, SlideKind.core);
    });

    test('classifies substantive slides as core', () {
      final body = 'Theorem 4.1\n${_words(70, 'eigenvalue')}';
      final c = classifySlide(body, page: 12, totalPages: 55);
      expect(c.kind, SlideKind.core);
      expect(c.important, isTrue);
      expect(c.wordCount, 73);
    });
  });

  group('estimateSlideMinutes and lecture estimation', () {
    test('realistic 55-slide lecture estimates ~75-110 min, not ~3.7h', () {
      final slides = <String>[
        'Operating Systems Lecture 7\nProcesses, Threads and Scheduling\nProf. Turing, Winter Term',
        'Outline\n1. Processes\n2. Threads\n3. Scheduling\n4. Synchronization\n5. Deadlocks',
        for (var i = 0; i < 5; i++) 'Part ${i + 1}\nCore concepts and examples for section ${i + 1}',
        for (var i = 0; i < 46; i++) 'Topic ${i + 1}: ${_words(68, 'scheduler')}',
        'References\n${_words(90, 'Tanenbaum')}',
        'Questions?\nThank you for listening! Reach out via email for office hours.',
      ];
      expect(slides.length, 55);

      final skippedTotal = slides.indexed.fold<double>(
        0.0,
        (sum, e) => sum + estimateSlideMinutes(classifySlide(e.$2, page: e.$1, totalPages: slides.length)),
      );
      expect(skippedTotal, inInclusiveRange(75.0, 110.0));

      final unskippedTotal = slides.indexed.fold<double>(
        0.0,
        (sum, e) => sum + estimateSlideMinutes(
          classifySlide(e.$2, page: e.$1, totalPages: slides.length),
          skipNonImportant: false,
        ),
      );
      expect(unskippedTotal, closeTo(skippedTotal + 9 * 0.25, 1e-9));
    });

    test('unitsOfNote uses pdfPageTexts and rescalePageUnits preserves edited and non-page units', () {
      final texts = <String>[
        'Algorithms Lecture 1\nAsymptotic Notation and Recurrences\nFall Semester 2026',
        'Outline\n1. Growth rates\n2. Master theorem\n3. Practice examples and summary',
        for (var i = 0; i < 6; i++) 'Slide ${i + 1}: ${_words(68, 'complexity')}',
        'References\n${_words(60, 'Cormen')}',
        'Questions?\nThank you for your attention during this first lecture session.',
      ];
      final units = unitsOfNote(NoteShape(noteId: 'n', title: 'Algo', pdfPages: texts.length, pdfPageTexts: texts));
      // (a deck: six slides of 70 words at 54 seconds, the other four skipped)
      expect(units.single.minutes, 5);

      final unscaled = [
        const StudyUnit(id: 'u1', noteId: 'n', title: 'Ch 1', fromPage: 0, toPage: 9, minutes: 20),
        const StudyUnit(id: 'u2', noteId: 'n', title: 'Ch 2', fromPage: 10, toPage: 19, minutes: 30, edited: true),
        const StudyUnit(id: 'u3', noteId: 'n', title: 'Doc', minutes: 15),
      ];
      final deep = rescalePageUnits(unscaled, fromPerPage: StudyPace.lecture.minutesPerPage, toPerPage: StudyPace.deep.minutesPerPage);
      expect(deep[0].minutes, 40);
      expect(deep[1].minutes, 30);
      expect(deep[2].minutes, 15);
      expect(rescalePageUnits(unscaled, fromPerPage: 0, toPerPage: 4.0), unscaled);
    });
  });
}
