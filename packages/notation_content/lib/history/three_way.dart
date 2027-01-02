/// The one way two states of a note are put together, given what both came from. Merging, cherry-picking and reverting are all this,
/// with another choice of the three:
///
/// |             | base                    | theirs                  |
/// |-------------|-------------------------|-------------------------|
/// | merge       | what both last had      | the other line          |
/// | cherry-pick | the version before C    | C                       |
/// | revert      | C                       | the version before C    |
library;

import 'dart:convert';
import 'dart:typed_data';

import '../collab/note_delta.dart';
import '../collab/replica.dart';
import '../data/note_data.dart';
import '../models/layers.dart';
import 'box_merge.dart';
import 'document_merge.dart';
import 'page_map.dart';
import 'pdf_page_merge.dart';

/// Which side a conflict is settled for. [both] keeps what is here and puts the other's beside it as a thing of its own.
enum MergeSide { ours, theirs, both }

enum MergeChangeType { added, removed, changed }

/// One thing [threeWay]'s `theirs` did to `base` that `ours` does not have yet.
class MergeChange {
  /// `kind:id`.
  final String key;
  final ElementKind kind;
  final String id;
  final MergeChangeType type;

  /// Its page in the merged note.
  final int page;

  /// Both sides changed it, in ways that cannot be put together: somebody has to choose.
  final bool conflict;

  /// What it was, what it is here and what it is there, with the page numbers of the merged note; null: not there.
  final Map<String, Object?>? base, ours, theirs;

  const MergeChange(this.key, this.kind, this.id, this.type, this.page, {this.conflict = false, this.base, this.ours, this.theirs});
}

class MergeResult {
  /// What to apply to `ours` to get the merged note.
  final List<CollabOp> ops;

  /// What `theirs` offers, whether it was picked or not.
  final List<MergeChange> changes;

  /// What had to come along with what was picked (a layer, the text of a comment), by `kind:id`.
  final Set<String> pulledIn;

  /// The pages of a note from PDFs, where the merge changes them or where the two sides' pages are in conflict (the [ops] are
  /// numbered for these pages; they are not ops themselves).
  final PageMergeResult? pages;

  /// The number each page of `ours` has in the result (negative: it is not in it); empty where the pages stay as they are. For what
  /// is kept by page number beside the note (see `page_moves`).
  final Map<int, int> oursPages;

  const MergeResult(this.ops, this.changes, this.pulledIn, {this.pages, this.oursPages = const {}});

  bool get changesPages => pages?.changesOurs ?? false;

  bool get isEmpty => ops.isEmpty && !changesPages;

  List<MergeChange> get conflicts => [for (final c in changes) if (c.conflict) c];
}

typedef _Element = ({ElementKind kind, String id, Map<String, Object?> data});

/// Puts what [theirs] changed since [base] into [ours]. [only]: just the changes of these `kind:id` (to pick some of them).
/// [choices]: how conflicts are settled, by `kind:id`; one that is not settled stays as it is in [ours]. [readImage] gives the bytes
/// of a picture of [theirs] by its path. [pages]: where the PDF pages of the three are in the result (see `mergePages`); without
/// it, a note from a PDF keeps the numbers of its pages. [numbered]: the three already say the same number for the same page (the
/// sync brings them to that first, see `alignPages`), so no pages are looked for. [otherwise]: how a conflict without a choice is
/// settled.
MergeResult threeWay(
  NoteData base,
  NoteData ours,
  NoteData theirs, {
  Set<String>? only,
  Map<String, MergeSide> choices = const {},
  Uint8List? Function(String path)? readImage,
  PageMergeResult? pages,
  bool numbered = false,
  MergeSide otherwise = MergeSide.ours,
}) {
  final eb = Replica.elementsOf(base), eo = Replica.elementsOf(ours), et = Replica.elementsOf(theirs);
  final map = pages?.map ?? (numbered || ours.pdfName != null || theirs.pdfName != null || base.pdfName != null ? const PageMap.same() : _pages(base, ours, theirs, eb, eo, et));

  Map<String, _Element> placed(Map<String, _Element> from, Map<int, int> pages) => {
        for (final e in from.entries) e.key: (kind: e.value.kind, id: e.value.id, data: _onPages(e.value, pages)),
      };
  var b = placed(eb, map.base), o = placed(eo, map.ours), t = placed(et, map.theirs);
  if (pages != null) {
    // a page one side took out and that stays: that side did not erase what was on it
    void restore(Map<String, _Element> side, Set<int> gone) {
      for (final e in eb.entries) {
        if (e.value.data['p'] case final int p when gone.contains(p) && !side.containsKey(e.key)) side[e.key] = b[e.key]!;
      }
    }

    restore(o, pages.oursGoneButKept);
    restore(t, pages.theirsGoneButKept);
    // what is on a page that is not in the result goes with it
    bool gone(_Element e) => e.data['p'] is int && (e.data['p'] as int) < 0;
    for (final side in [b, o, t]) {
      side.removeWhere((_, e) => gone(e));
    }
    b = _onFiles(b, pages.baseFiles);
    o = _onFiles(o, pages.oursFiles);
    t = _onFiles(t, pages.theirsFiles);
    _samePageNotes(b, o, t, base, ours, theirs, pages);
  }
  String? print(Map<String, Object?>? data) => data == null ? null : NoteDelta.digestOf(data);

  final result = <String, _Element>{...o};
  final changes = <MergeChange>[];
  final taken = <String>{}; // what came from theirs
  for (final key in {...b.keys, ...t.keys}) {
    final was = b[key]?.data, mine = o[key]?.data, other = t[key]?.data;
    if (print(other) == print(was) || print(mine) == print(other)) continue; // they did not change it, or it is here already
    final element = t[key] ?? b[key]!;
    final type = was == null ? MergeChangeType.added : (other == null ? MergeChangeType.removed : MergeChangeType.changed);
    final picked = only == null || only.contains(key);
    var value = other;
    var conflict = print(mine) != print(was);
    if (element.kind == ElementKind.look) {
      // (how handwriting is shown is never removed, only switched off, and of two choices the later one wins: nothing to ask about)
      if (other == null) {
        value = mine == null ? null : {...mine, 'ink': true};
      } else if (conflict && mine != null && (mine['at'] as num? ?? 0) > (other['at'] as num? ?? 0)) {
        value = mine;
      }
      conflict = false;
      if (print(value) == print(mine)) continue;
    }
    if (conflict) {
      final take = choices[key] ?? otherwise;
      Map<String, Object?>? together;
      if (element.kind == ElementKind.box) {
        together = mergeBoxData(was, mine, other);
      } else if (element.kind == ElementKind.note && element.id == 'setup') {
        final setup = _mergeSetup(was ?? const {}, mine ?? const {}, other ?? const {}, take);
        together = setup.data;
        if (setup.conflict) {
          value = together;
          together = null;
        }
      } else if (element.kind == ElementKind.note && element.id == 'doc') {
        final doc = mergeDocumentData(was ?? const {}, mine ?? const {}, other ?? const {}, take: take.name);
        together = doc.data;
        if (doc.conflict) {
          value = together;
          together = null;
        }
      }
      if (together != null) {
        value = together;
        conflict = false;
      }
    }
    changes.add(MergeChange(key, element.kind, element.id, type, (value?['p'] ?? mine?['p'] ?? was?['p']) as int? ?? 0, conflict: conflict, base: was, ours: mine, theirs: other));
    if (!picked) continue;
    if (conflict) {
      final take = choices[key] ?? otherwise;
      // (the settings and the document were put together above as the choice says)
      final whole = element.kind != ElementKind.note || (element.id != 'setup' && element.id != 'doc');
      if (whole && take == MergeSide.ours) continue;
      if (whole && take == MergeSide.both && element.kind != ElementKind.note && element.kind != ElementKind.field) {
        if (other == null) continue;
        final copy = '${element.id}~theirs';
        result['${element.kind.name}:$copy'] = (kind: element.kind, id: copy, data: other);
        taken.add('${element.kind.name}:$copy');
        continue;
      }
      if (!whole && take == MergeSide.ours && element.id != 'setup') continue;
    }
    if (value == null) {
      result.remove(key);
    } else {
      result[key] = (kind: element.kind, id: element.id, data: value);
      taken.add(key);
    }
  }

  final pulled = _dependencies(result, t, taken);

  if (pages != null) _onSiblingFiles(result, pages.siblingFiles);

  const version = Version(1, 'merge');
  final ops = <CollabOp>[];
  for (final e in result.entries) {
    final before = eo[e.key]?.data;
    if (print(before) == print(e.value.data)) continue;
    final data = {...e.value.data};
    if (e.value.kind == ElementKind.image && before == null) {
      final id = e.value.id.endsWith('~theirs') ? e.value.id.substring(0, e.value.id.length - 7) : e.value.id;
      final path = [for (final list in theirs.images.values) ...list].where((m) => m.id == id).firstOrNull?.path;
      final bytes = path == null ? null : (readImage ?? Replica.imageBytes)(path);
      if (bytes != null) {
        data['bytes'] = base64Encode(bytes);
        data['ext'] = Replica.imageExtension(path!);
      }
    }
    ops.add(CollabOp(e.value.kind, e.value.id, version, data: data));
  }
  for (final e in eo.entries) {
    if (!result.containsKey(e.key) && e.value.kind != ElementKind.note) ops.add(CollabOp(e.value.kind, e.value.id, version, deleted: true));
  }
  return MergeResult(ops, changes, pulled, oursPages: map.ours, pages: pages != null && (pages.changesOurs || pages.conflict) ? pages : null);
}

/// [elements] with what was filled into forms under the numbers the files have in the result (a field is named `file:name`, the
/// first file's by its name alone).
Map<String, _Element> _onFiles(Map<String, _Element> elements, Map<int, int> files) {
  final number = RegExp(r'^([0-9]+):(.*)$', dotAll: true);
  final out = <String, _Element>{};
  for (final e in elements.entries) {
    if (e.value.kind != ElementKind.field) {
      out[e.key] = e.value;
      continue;
    }
    final m = number.firstMatch(e.value.id);
    final file = m == null ? 0 : int.parse(m[1]!);
    final name = m == null ? e.value.id : m[2]!;
    final now = files[file];
    if (now == null) continue; // (its file is not in the result)
    final id = now == 0 ? name : '$now:$name';
    out['${ElementKind.field.name}:$id'] = (kind: e.value.kind, id: id, data: e.value.data);
  }
  return out;
}

/// Gives what is filled into the fields of a file to the files that hold pages in place of pages of it, so that a field on an edited
/// page still shows it.
void _onSiblingFiles(Map<String, _Element> result, Map<int, Set<int>> siblings) {
  if (siblings.isEmpty) return;
  final number = RegExp(r'^([0-9]+):(.*)$', dotAll: true);
  for (final e in [...result.values]) {
    if (e.kind != ElementKind.field) continue;
    final m = number.firstMatch(e.id);
    final file = m == null ? 0 : int.parse(m[1]!);
    final name = m == null ? e.id : m[2]!;
    for (final other in siblings[file] ?? const <int>{}) {
      final id = other == 0 ? name : '$other:$name';
      result.putIfAbsent('${ElementKind.field.name}:$id', () => (kind: e.kind, id: id, data: e.data));
    }
  }
}

/// Which pages are notebook pages, and where the written document begins, go with the pages: they are not settings of their own that
/// two sides could disagree about, so all three are given what the result has.
void _samePageNotes(Map<String, _Element> b, Map<String, _Element> o, Map<String, _Element> t, NoteData base, NoteData ours, NoteData theirs,
    PageMergeResult pages) {
  final native = [
    for (var i = 0; i < pages.sources.length; i++)
      if ((pages.sources[i].from == PageSource.ours ? ours : theirs).nativePages.contains(pages.sources[i].page)) i,
  ];
  int? moved(int? page, Map<int, int> map) {
    if (page == null) return null;
    final at = PageMap.of(map, page);
    return at < 0 ? null : at;
  }

  final was = moved(base.documentPage, pages.map.base), mine = moved(ours.documentPage, pages.map.ours), other = moved(theirs.documentPage, pages.map.theirs);
  final document = mine == was && other != was ? other : mine;
  for (final side in [b, o, t]) {
    final setup = side['note:setup'];
    if (setup == null) continue;
    side['note:setup'] = (kind: setup.kind, id: setup.id, data: {...setup.data, 'nat': native, 'docp': document});
  }
}

/// [element] with its page numbers as they are in the merged note.
Map<String, Object?> _onPages(_Element element, Map<int, int> pages) {
  final data = element.data;
  if (pages.isEmpty) return data;
  if (element.kind == ElementKind.note) {
    if (element.id != 'setup') return data;
    final native = data['nat'];
    return {
      ...data,
      if (native is List) 'nat': [for (final p in native) PageMap.of(pages, p as int)]..sort(),
      if (data['docp'] != null) 'docp': PageMap.of(pages, data['docp'] as int),
    };
  }
  final page = data['p'];
  return page is int ? {...data, 'p': PageMap.of(pages, page)} : data;
}

PageMap _pages(NoteData base, NoteData ours, NoteData theirs, Map<String, _Element> eb, Map<String, _Element> eo, Map<String, _Element> et) {
  ElementPages pages(Map<String, _Element> e) => {for (final x in e.entries) if (x.value.data['p'] case final int p) x.key: p};
  final pb = pages(eb), po = pages(eo), pt = pages(et);
  // the base pages on which a side added or changed something (a change of only the number of the page is none)
  Set<int> changed(Map<String, _Element> side, ElementPages at) {
    String bare(Map<String, Object?> d) => NoteDelta.digestOf({...d}..remove('p'));
    final out = <int>{};
    for (final x in at.entries) {
      final was = eb[x.key];
      if (was == null) {
        out.add(x.value);
      } else if (bare(was.data) != bare(side[x.key]!.data)) {
        out.add(pb[x.key] ?? x.value);
      }
    }
    return out;
  }

  return PageMap.between(
    base: pb,
    ours: po,
    theirs: pt,
    oursRects: rectsByPage(ours),
    theirsRects: rectsByPage(theirs),
    oursChanged: changed(eo, po),
    theirsChanged: changed(et, pt),
  );
}

/// The settings of the pages: each is taken from the side that changed it, the layers one by one.
({Map<String, Object?> data, bool conflict}) _mergeSetup(Map<String, Object?> base, Map<String, Object?> ours, Map<String, Object?> theirs, MergeSide take) {
  final out = <String, Object?>{...ours};
  var conflict = false;
  for (final key in {...base.keys, ...theirs.keys}) {
    final b = jsonEncode(base[key]), o = jsonEncode(ours[key]), t = jsonEncode(theirs[key]);
    if (t == b || t == o) continue;
    if (key == 'layers') {
      final layers = _mergeLayers(base[key] as String?, ours[key] as String?, theirs[key] as String?, take);
      out[key] = layers.text;
      conflict = conflict || layers.conflict;
    } else if (o == b) {
      out[key] = theirs[key];
    } else {
      conflict = true;
      if (take == MergeSide.theirs) out[key] = theirs[key];
    }
  }
  return (data: out, conflict: conflict);
}

({String? text, bool conflict}) _mergeLayers(String? base, String? ours, String? theirs, MergeSide take) {
  Map<String, NoteLayer> byId(String? text) => {for (final l in LayerStack.fromJsonText(text).layers) l.id: l};
  final b = byId(base), t = byId(theirs);
  final out = byId(ours);
  var conflict = false;
  for (final id in {...b.keys, ...t.keys}) {
    final was = b[id], mine = out[id], other = t[id];
    if (other == was || other == mine) continue;
    if (mine != was) {
      conflict = true;
      if (take != MergeSide.theirs) continue;
    }
    if (other == null) {
      out.remove(id);
    } else {
      out[id] = other;
    }
  }
  return (text: LayerStack(out.values).toJsonText(), conflict: conflict);
}

/// Brings along what the things that came from [theirs] need: their layer, and the text a comment mark belongs to.
Set<String> _dependencies(Map<String, _Element> result, Map<String, _Element> theirs, Set<String> taken) {
  final pulled = <String>{};
  for (final key in [...taken]) {
    final data = result[key]?.data;
    final comment = data?['cb'];
    if (comment is String) {
      final box = 'box:$comment';
      final there = theirs[box];
      if (!result.containsKey(box) && there != null) {
        result[box] = there;
        taken.add(box);
        pulled.add(box);
      }
    }
  }
  final setup = result['note:setup'];
  if (setup == null) return pulled;
  final layers = {for (final l in LayerStack.fromJsonText(setup.data['layers'] as String?).layers) l.id: l};
  final others = {for (final l in LayerStack.fromJsonText(theirs['note:setup']?.data['layers'] as String?).layers) l.id: l};
  var added = false;
  for (final key in taken) {
    final layer = result[key]?.data['ly'];
    if (layer is! String || layers.containsKey(layer)) continue;
    final there = others[layer];
    if (there == null) continue;
    final group = others[there.group];
    if (group != null) layers.putIfAbsent(group.id, () => group);
    layers[layer] = there;
    added = true;
  }
  if (added) {
    result['note:setup'] = (kind: setup.kind, id: setup.id, data: {...setup.data, 'layers': LayerStack(layers.values).toJsonText()});
    pulled.add('note:setup');
  }
  return pulled;
}
