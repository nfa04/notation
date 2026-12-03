import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import '../pdf/page_jobs.dart' show PageJobDropped;
import '../pdf/pdf_links.dart';

/// The links of the pages of an imported PDF: read when a page asks for them (once, and not again until [forget]), and what a tap on
/// one does. The editor's page tiles each listen to [of] their page.
class PdfLinksController {
  /// Reads the links of page `index` of the note (through the queue of the page's other work, so that reading them never holds a
  /// picture up).
  final Future<PdfPageLinks> Function(int index) loader;

  /// Scrolls to page `index` of the note.
  final void Function(int index) jumpTo;

  /// The page of the note a link on page `from` leads to when it leads to page `dest` of its file; null if that is not in the note.
  final int? Function(int from, int dest) pageOf;

  /// Opens an address; the default hands it to the system.
  final Future<bool> Function(Uri url) openUrl;

  PdfLinksController({required this.loader, required this.jumpTo, required this.pageOf, Future<bool> Function(Uri url)? openUrl})
      : openUrl = openUrl ?? ((url) => launchUrl(url, mode: LaunchMode.externalApplication));

  final Map<int, ValueNotifier<PdfPageLinks?>> _links = {};
  final Map<int, Future<void>> _loading = {};
  bool _disposed = false;

  /// The links of page [index] once they are read (null until then); asks for them the first time.
  ValueListenable<PdfPageLinks?> of(int index) {
    final notifier = _links.putIfAbsent(index, () => ValueNotifier(null));
    if (notifier.value == null && !_loading.containsKey(index)) _load(index, notifier);
    return notifier;
  }

  void _load(int index, ValueNotifier<PdfPageLinks?> notifier) {
    late final Future<void> loading;
    loading = loader(index).then<void>((links) {
      // (not when the links were let go of meanwhile: the PDF changed)
      if (!_disposed && identical(_loading[index], loading)) notifier.value = links;
    }, onError: (Object e) {
      if (identical(_loading[index], loading)) _loading.remove(index); // (asked for again when the page is shown)
      if (e is! PageJobDropped) debugPrint('reading the links of page ${index + 1} failed: $e');
    });
    _loading[index] = loading;
  }

  /// Lets go of what was read ([only] that page's, else all): the PDF changed.
  void forget([int? only]) {
    if (only == null) {
      _loading.clear();
      for (final n in _links.values) {
        n.value = null;
      }
    } else {
      _loading.remove(only);
      _links[only]?.value = null;
    }
  }

  /// A tap on [link] of page [from]: opens its address, or goes to its page. False when it leads nowhere.
  bool follow(int from, PdfLinkSpot link) {
    final url = link.url;
    if (url != null) {
      if (!link.opens) return false;
      unawaited(openUrl(url).then((_) {}, onError: (Object e) => debugPrint('opening $url failed: $e')));
      return true;
    }
    final dest = link.page;
    final shown = dest == null ? null : pageOf(from, dest);
    if (shown == null) return false;
    jumpTo(shown);
    return true;
  }

  void dispose() {
    _disposed = true;
    for (final n in _links.values) {
      n.dispose();
    }
    _links.clear();
  }
}
