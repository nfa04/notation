import '../core/cloze.dart';

/// The kinds of cards there are.
abstract final class CardKind {
  /// A question and its answer (Markdown, formulas as `$...$`).
  static const basic = 'basic';

  /// A text with parts hidden (`{{c1::...}}`): [Flashcard.front] is the text, [Flashcard.back] words added to the answer, and
  /// `media['n']` the number of the part this card asks for.
  static const cloze = 'cloze';

  /// A part of a page of a note, with parts of it covered: see `RegionCard`.
  static const region = 'region';
}

/// One card: a question on the front, its answer on the back.
class Flashcard {
  final String front;
  final String back;

  /// The page (zero-based) the card is from, when the model said.
  final int? page;

  /// One of [CardKind].
  final String kind;

  /// What a card that is not [CardKind.basic] needs besides its texts (JSON-like: maps, lists, strings and numbers).
  final Map<String, Object?>? media;

  const Flashcard(this.front, this.back, {this.page, this.kind = CardKind.basic, this.media});

  /// A cloze card asking for part [number] of [text]; [extra] is shown under the answer.
  Flashcard.cloze(String text, int number, {String extra = '', this.page})
      : front = text,
        back = extra,
        kind = CardKind.cloze,
        media = {'n': number};

  /// The number of the hidden part a cloze card asks for.
  int get clozeNumber => (media?['n'] as num?)?.toInt() ?? 1;

  /// What makes this card another than the other cards of its source: the question, and for a cloze card which part it hides (the
  /// cards of one text are as many cards as it hides parts), for a card of a page where on which page and which cover it lifts.
  String get identity => switch (kind) {
        CardKind.cloze => '$front#c$clozeNumber',
        CardKind.region => 'region:${media?['picture']}:${media?['ask']}:${media?['reverse'] == true ? 'r' : ''}',
        _ => front,
      };

  /// The question and the answer as they are shown (Markdown): for a cloze card the text with the part hidden, and with it shown.
  (String, String) get faces {
    if (kind != CardKind.cloze) return (front, back);
    final (f, b) = clozeFaces(front, clozeNumber);
    return (f, back.trim().isEmpty ? b : '$b\n\n$back');
  }
}

/// One card for each part [text] hides (none when it hides nothing).
List<Flashcard> clozeCards(String text, {String extra = '', int? page}) => [for (final n in clozeNumbers(text)) Flashcard.cloze(text, n, extra: extra, page: page)];

/// What a card of a part of a page holds besides its texts ([Flashcard.media] of a [CardKind.region] card): the picture of the part,
/// where it was (to open the note there), the parts covered on it, and which one this card asks for.
///
/// The picture is taken when the card is made (a card is asked without the note: on another device, on the web, after the note was
/// deleted, in Anki); the note and its page are kept to go back to.
class RegionCard {
  /// The id of the picture (see `CardRepository.putPicture`) and its size in pixels.
  final String picture;
  final int width, height;

  /// The note, its page (zero-based) and the part of the page (in the page's units) the picture shows.
  final String? note;
  final int? page;
  final List<double>? area;

  /// The covers, as parts of the picture (left, top, width, height, each 0 to 1).
  final List<List<double>> masks;

  /// The cover this card asks for (-1: none, the picture is the question or the answer as it is).
  final int ask;

  /// Whether the other covers stay on while one is asked (all hidden, one asked), or come off (only the one asked is hidden).
  final bool hideAll;

  /// The picture is the answer to a typed question instead of the question.
  final bool reverse;

  /// How often the covers were edited (see `CardRepository.saveOcclusion`): of two versions of a card on two devices the higher one wins.
  final int rev;

  const RegionCard({
    required this.picture,
    required this.width,
    required this.height,
    this.note,
    this.page,
    this.area,
    this.masks = const [],
    this.ask = -1,
    this.hideAll = false,
    this.reverse = false,
    this.rev = 0,
  });

  /// A cover that is not there any more: the slot stays so that the covers after it keep their numbers (and so their cards and history).
  static bool isEmptyMask(List<double> r) => r.length < 4 || r[2] <= 0 || r[3] <= 0;

  /// This card with other covers (and whether the others stay on), keeping the rest.
  RegionCard withCovers(List<List<double>> masks, {required bool hideAll, int? rev, int ask = -1}) =>
      RegionCard(picture: picture, width: width, height: height, note: note, page: page, area: area, masks: masks, ask: ask, hideAll: hideAll, reverse: reverse, rev: rev ?? this.rev);

  static RegionCard? of(Flashcard card) {
    final m = card.media;
    if (card.kind != CardKind.region || m == null || m['picture'] is! String) return null;
    List<double>? nums(Object? o) => o is List ? [for (final v in o) if (v is num) v.toDouble()] : null;
    return RegionCard(
      picture: m['picture'] as String,
      width: (m['w'] as num?)?.toInt() ?? 1,
      height: (m['h'] as num?)?.toInt() ?? 1,
      note: m['note'] as String?,
      page: (m['page'] as num?)?.toInt(),
      area: nums(m['area']),
      masks: [for (final r in (m['masks'] as List?) ?? const []) if (nums(r) case final n? when n.length == 4) n],
      ask: (m['ask'] as num?)?.toInt() ?? -1,
      hideAll: m['hideAll'] == true,
      reverse: m['reverse'] == true,
      rev: (m['rev'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, Object?> toMedia() => {
        'picture': picture,
        'w': width,
        'h': height,
        'note': ?note,
        'page': ?page,
        'area': ?area,
        if (masks.isNotEmpty) 'masks': masks,
        'ask': ask,
        if (hideAll) 'hideAll': true,
        if (reverse) 'reverse': true,
        if (rev > 0) 'rev': rev,
      };

  /// The card: [question] and [answer] are the texts with the picture (either may be empty).
  Flashcard card({String question = '', String answer = ''}) =>
      Flashcard(question, answer, page: page, kind: CardKind.region, media: toMedia());

  /// The covers drawn on [front] (or the back): the one asked is filled on the front and outlined on the back; the others are filled
  /// on both when [hideAll], else not drawn. The answer is (rect, asked, filled).
  List<(List<double>, bool, bool)> coversOn({required bool front}) => [
        for (final (i, r) in masks.indexed)
          if (isEmptyMask(r)) ...const <(List<double>, bool, bool)>[] else if (i == ask) (r, true, front) else if (hideAll) (r, false, true),
      ];

  /// One card for each cover (none without covers).
  /// [labels] are what is under each cover (typed, optional): the answer of its card, as text.
  static List<Flashcard> coverCards(RegionCard base, {List<String> labels = const []}) => [
        for (var i = 0; i < base.masks.length; i++)
          if (!isEmptyMask(base.masks[i]))
          RegionCard(
            picture: base.picture,
            width: base.width,
            height: base.height,
            note: base.note,
            page: base.page,
            area: base.area,
            masks: base.masks,
            ask: i,
            hideAll: base.hideAll,
            rev: base.rev,
          ).card(answer: i < labels.length ? labels[i].trim() : ''),
      ];
}
