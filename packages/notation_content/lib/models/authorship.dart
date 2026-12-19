/// Who is using this device, as it goes on what they add to a note (a stroke, a text box, a picture, a highlight),
/// so that a note that several people work on, in a live session or on copies, knows who added what.
///
/// What is stored with a thing is an *author* string: `<user id>:<name>` when the person has an id (they all do
/// once the app has started: the id is made on first use and never changes, so two people who both call themselves
/// "Ben" stay apart), or just the name for what was made before ids, or by an older version. [Author] reads and
/// writes it.
///
/// One of these is made in `main()` and handed to the profile (which sets it), the live-session service and whatever adds things to a
/// note; there is no global one.
class Authorship {
  String? _name;
  String? _id;

  /// The name to show for the person using this device; null while there is none.
  String? get name => _name;

  /// The id of the person using this device (set when the app starts); null in tests that do not have one.
  String? get id => _id;

  /// What goes on what the person adds now: null if there is neither a name nor an id.
  String? get current => Author.encode(_name, _id);

  /// Sets the name (nothing for an empty one); the id stays.
  void set(String? value) {
    final v = value?.trim();
    _name = v == null || v.isEmpty ? null : v;
  }

  /// Sets the id of the person (see [Author.isId]); null for none.
  void setId(String? value) => _id = value != null && Author.isId(value) ? value : null;
}

/// An author as written with a thing: a name and, usually, the id of the person.
class Author {
  final String? id;
  final String name;

  const Author(this.name, {this.id});

  static final _idPattern = RegExp(r'^[0-9a-f]{16}$');

  /// Whether [value] looks like the id of a person (16 hex digits).
  static bool isId(String value) => _idPattern.hasMatch(value);

  /// The invisible mark that ends the author string of a stroke that was made by the app (writing in the person's own hand, see
  /// `hand_synth.dart`) and not written by them. It is kept inside the author string because that is already stored, synced and carried
  /// with every stroke (copies, cuts, undo, history) in every format: no new column, no new field in a file, and an older version that
  /// does not know it shows the same name (the mark is a zero-width character). [parse] leaves it out of the name.
  static const String syntheticMark = '\u2063';

  /// Whether [author] (an author string, or null) carries [syntheticMark].
  static bool isSynthetic(String? author) => author != null && author.endsWith(syntheticMark);

  /// [author] with [syntheticMark] on its end (the mark alone for none); the same string back if it has it already.
  static String markSynthetic(String? author) => isSynthetic(author) ? author! : '${author ?? ''}$syntheticMark';

  /// [author] without [syntheticMark] (null if nothing else was there).
  static String? unmarkSynthetic(String? author) {
    if (!isSynthetic(author)) return author;
    final rest = author!.substring(0, author.length - syntheticMark.length);
    return rest.isEmpty ? null : rest;
  }

  /// The string to write for [name] and [id]; null if both are missing.
  static String? encode(String? name, String? id) {
    final n = name?.trim() ?? '';
    if (id == null || !isId(id)) return n.isEmpty ? null : n;
    return '$id:$n';
  }

  /// Reads an author string (null for null).
  static Author? parse(String? text) {
    text = unmarkSynthetic(text);
    if (text == null) return null;
    if (text.length > 17 && text[16] == ':' && isId(text.substring(0, 16))) return Author(text.substring(17), id: text.substring(0, 16));
    if (text.length == 17 && text[16] == ':' && isId(text.substring(0, 16))) return Author('', id: text.substring(0, 16));
    return Author(text);
  }

  /// The short form of an id to tell two people of one name apart: its first four digits.
  static String shortId(String id) => id.substring(0, 4);

  /// The words to show for each of [authors] (author strings, or null for not known): the name, with the start of
  /// the id after it where two different people have the same name ("Ben (#a3f2)"), and "Unnamed" for none.
  /// [unknown] is the word for null.
  static Map<String?, String> labels(Iterable<String?> authors, {required String unknown, required String unnamed}) {
    final distinct = {...authors};
    final parsed = {for (final a in distinct) a: parse(a)};
    // (one person's synthetic and written lines are two strings but one person: counted once)
    final byName = <String, int>{};
    final people = <String, Author>{};
    for (final a in parsed.values) {
      if (a != null) people['${a.id}:${a.name}'] = a;
    }
    for (final a in people.values) {
      byName[a.name] = (byName[a.name] ?? 0) + 1;
    }
    return {
      for (final e in parsed.entries)
        e.key: switch (e.value) {
          null => unknown,
          final a => () {
              final base = a.name.isEmpty ? unnamed : a.name;
              final clash = (byName[a.name] ?? 0) > 1 || a.name.isEmpty;
              return clash && a.id != null ? '$base (#${shortId(a.id!)})' : base;
            }(),
        },
    };
  }
}
