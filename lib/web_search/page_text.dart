import '../ai/text_provider.dart' show AiCancel;
import '../capture/article.dart';
import '../l10n/language.dart';
import 'package:notation_content/util/apart.dart';
import '../util/public_host.dart';
import 'web_fetch.dart';
import 'web_search.dart';

/// How much of one page is read.
const maxPageText = 20000;

/// Less than this is a wall or an empty frame, not the page.
const _least = 200;

/// A page longer than this is taken apart on another isolate: it would be felt on the screen.
const _apartFrom = 100000;

final _links = RegExp(r'!?\[([^\]\n]*)\]\([^)\n]*\)');
final _addresses = RegExp(r'\bhttps?://\S+');

/// The words of a page without their addresses (those are of no use to anybody: only results of a search are ever opened).
String _wordsOf(String source, bool plain, Uri url) {
  final text = plain ? source : (extractArticle(source, url: url, maxChars: maxPageText)?.markdown ?? '');
  return text.replaceAllMapped(_links, (m) => m[1]!).replaceAll(_addresses, '').trim();
}

// (a function of its own: a closure made in [readWebPage] would take what that captured along to the other isolate)
Future<String> _wordsApart(String source, bool plain, Uri url) => runApart(() => _wordsOf(source, plain, url));

/// The words of [hit]'s page; when it cannot be opened (blocked, behind a payment, not allowed from a browser), the excerpt the search
/// gave. Throws when there is neither.
Future<WebPage> readWebPage(WebHit hit, {WebGet get = webGet, HostResolver? lookup, AiCancel? cancel, DateTime Function() now = DateTime.now}) async {
  Object failure;
  try {
    final reply = await fetchWebPage(hit.url, get: get, lookup: lookup, cancel: cancel);
    final source = reply.text;
    final plain = reply.contentType.toLowerCase().startsWith('text/plain');
    final text = source.length > _apartFrom ? await _wordsApart(source, plain, hit.url) : _wordsOf(source, plain, hit.url);
    if (text.length >= _least) return WebPage(hit, text.length > maxPageText ? text.substring(0, maxPageText) : text, now());
    failure = StateError(tr('The page has no text that can be read.'));
  } catch (e) {
    failure = e;
  }
  if (cancel?.cancelled ?? false) throw const WebStopped();
  final excerpt = hit.excerpt.trim();
  if (excerpt.isEmpty) throw failure;
  return WebPage(hit, excerpt, now(), excerptOnly: true);
}
