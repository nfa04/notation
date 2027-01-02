import 'package:flutter/widgets.dart';

import 'package:notation_content/data/note_pdfs.dart';
import '../pdf/note_pdf_editor.dart';
import '../pdf/pdf_content_editor.dart';

/// Holds the editor's in-flight PDF content editing state: the open native
/// editor, per-page object caches and loading flags, active selection and inline
/// text editing handles, drag/resize/turn geometry, font lookups, undo file
/// chain, and replaced multi-PDF table file heads.
class PdfEditController extends ChangeNotifier {
  NotePdfEditor? editor;
  bool opening = false;
  bool busy = false;
  Future<void>? work;
  final Map<int, List<PdfEditObject>> objects = {};
  final Set<int> loading = {};
  (int, PdfEditObject)? selected;
  (int, PdfEditObject, TextEditingController, FocusNode)? inline;
  ({String family, double factor, TextStyle style})? inlineFit;
  final ValueNotifier<Rect?> box = ValueNotifier(null);
  final ValueNotifier<double?> turn = ValueNotifier(null);
  Offset turnMoved = Offset.zero;
  Rect? resizeStart;
  Offset resizeMoved = Offset.zero;
  PdfEditObject? infoFor;
  Future<PdfFontInfo>? info;
  final List<(String, String?, String)> undo = [];
  final Map<String, NotePdf> fileHeads = {};

  /// Clears per-page object caches, selection, and transient drag/turn state.
  void clearPageState() {
    objects.clear();
    loading.clear();
    selected = null;
    box.value = null;
    turn.value = null;
  }

  /// Disposes any active inline text controller and focus node and clears inline state.
  void disposeInline() {
    final current = inline;
    if (current != null) {
      current.$3.dispose();
      current.$4.dispose();
      inline = null;
      inlineFit = null;
    }
  }

  @override
  void dispose() {
    disposeInline();
    box.dispose();
    turn.dispose();
    super.dispose();
  }
}
