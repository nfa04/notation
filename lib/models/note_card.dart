import '../markdown/mention.dart' show noteLink;

/// A note card on a board: a text box whose whole text is one link to a note, `[title](note:id)`. Nothing new is stored for it, so
/// cards are saved, synced, merged and exported like any text box, and the notes that are on a board count it as a backlink (see
/// `LinkRepository`). The title in the link is only what it was when the card was made: the board shows the note's title as it is now.
final _cardText = RegExp(r'^\[[^\]]*\]\(note:([^)\s]+)\)$');

/// The id of the note a card with this [text] stands for, or null if the text is not a card.
String? noteCardId(String text) => _cardText.firstMatch(text.trim())?.group(1);

/// The text of a card for the note [id] called [title].
String noteCardText(String id, String title) => noteLink(id, title);

/// The size a card is made with (page units).
const noteCardWidth = 240.0, noteCardHeight = 112.0;
