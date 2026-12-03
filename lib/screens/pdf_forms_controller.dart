import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pdf_overlay/pdf_overlay.dart' show PdfFormKind;

import '../pdf/page_jobs.dart' show PageJobDropped;
import '../pdf/pdf_forms.dart';

/// The form fields of the pages of an imported PDF and what was filled into them: the fields are read when a page asks for them (once, and
/// not again until [forget]); the values are the note's ([values], the map the note saves and syncs, held here so that the editor's
/// snapshot of the note is the one the screen shows). The editor's page tiles each listen to [of] their page, and to this for the values.
class PdfFormsController extends ChangeNotifier {
  /// Reads the fields of page `index` of the note (through the queue of the page's other work, so that it never holds a picture up).
  final Future<PdfPageForms> Function(int index) loader;

  /// Called when a value was changed by the person (the editor saves, and tells the others of a live session).
  final void Function() onChanged;

  PdfFormsController({required this.loader, required this.onChanged});

  /// What was filled in, by field key (see [NoteData.formValues]). A field that is not here has what its PDF gave it.
  final Map<String, List<String>> values = {};

  /// Where the fields come from; the editor sets it (with [useSource]) when the PDF is opened.
  PdfFormSource source = PdfFormSource.empty;

  /// Whether the note's PDFs have form fields at all (known a moment after the PDF is opened).
  final ValueNotifier<bool> hasFields = ValueNotifier(false);

  /// Whether the next PDF export makes the form part of the pages (the fields can no longer be filled in) instead of leaving them to fill
  /// in. Not kept: every export starts with the fields left fillable.
  final ValueNotifier<bool> flatten = ValueNotifier(false);

  /// The note's PDFs are [s] now: what was read of the old ones is let go of.
  void useSource(PdfFormSource s) {
    source = s;
    forget();
    unawaited(() async {
      final all = await s.all();
      if (!_disposed && identical(s, source)) hasFields.value = all.isNotEmpty;
    }());
  }

  final Map<int, ValueNotifier<PdfPageForms?>> _pages = {};
  final Map<int, Future<void>> _loading = {};
  bool _disposed = false;

  /// The fields of page [index] once they are read (null until then); asks for them the first time.
  ValueListenable<PdfPageForms?> of(int index) {
    final notifier = _pages.putIfAbsent(index, () => ValueNotifier(null));
    if (notifier.value == null && !_loading.containsKey(index)) _load(index, notifier);
    return notifier;
  }

  void _load(int index, ValueNotifier<PdfPageForms?> notifier) {
    late final Future<void> loading;
    loading = loader(index).then<void>((forms) {
      if (!_disposed && identical(_loading[index], loading)) notifier.value = forms;
    }, onError: (Object e) {
      if (identical(_loading[index], loading)) _loading.remove(index); // (asked for again when the page is shown)
      if (e is! PageJobDropped) debugPrint('reading the form of page ${index + 1} failed: $e');
    });
    _loading[index] = loading;
  }

  /// What field [f] has now: what was filled in, else what its PDF has.
  List<String> valueOf(PageField f) => values[f.key] ?? f.fileValue;

  /// Whether [f] has something other than what its PDF has.
  bool changed(PageField f) => values.containsKey(f.key);

  /// Gives [f] the value [v] (a value that is the one its PDF has is no change, and is not kept).
  void set(PageField f, List<String> v) {
    final was = valueOf(f);
    if (listEquals(was, v)) return;
    if (listEquals(f.fileValue, v)) {
      values.remove(f.key);
    } else {
      values[f.key] = List.of(v);
    }
    notifyListeners();
    onChanged();
  }

  /// Puts a checkbox on or off, or a radio button on (its group takes its value).
  void toggle(PageField f, String? onValue, {required bool radio}) {
    final on = onValue ?? 'Yes';
    final now = valueOf(f).firstOrNull;
    if (radio) {
      set(f, [on]);
    } else {
      set(f, [now == null || now == 'Off' ? on : 'Off']);
    }
  }

  /// Whether a checkbox or radio widget showing [onValue] of [f] is on.
  bool isOn(PageField f, String? onValue) {
    final v = valueOf(f).firstOrNull;
    if (v == null || v == 'Off') return false;
    return f.field.kind == PdfFormKind.radio ? v == (onValue ?? 'Yes') : true;
  }

  /// A number that changes when the values do (what the editor's signature of the note takes in).
  int get signature => Object.hashAll([for (final k in values.keys.toList()..sort()) Object.hash(k, Object.hashAll(values[k]!))]);

  /// Lets go of what was read ([only] that page's, else all): the PDF changed.
  void forget([int? only]) {
    if (only == null) {
      _loading.clear();
      source.forget();
      for (final n in _pages.values) {
        n.value = null;
      }
    } else {
      _loading.remove(only);
      _pages[only]?.value = null;
    }
  }

  /// The values came from elsewhere (the note was opened, or a copy of it came in): the screen shows them.
  void replaceValues(Map<String, List<String>> now) {
    values
      ..clear()
      ..addAll({for (final e in now.entries) e.key: List.of(e.value)});
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    hasFields.dispose();
    flatten.dispose();
    for (final n in _pages.values) {
      n.dispose();
    }
    _pages.clear();
    super.dispose();
  }
}
