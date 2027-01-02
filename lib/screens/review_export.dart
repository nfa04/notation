
import '../util/user_message.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:path_provider/path_provider.dart';

import '../ai/flashcards.dart' show CardKind, Flashcard, RegionCard;
import '../core/spaced_repetition.dart' show CardSchedule;
import '../data/card_repository.dart';
import '../data/note_repository.dart';
import '../export/anki_export.dart';
import '../export/anki_import.dart';
import '../export/file_dialogs.dart';
import '../l10n/language.dart';
import '../l10n/text.dart';
import 'card_picture.dart';

/// Saves the review cards (those of [source], a note; null: all) as an Anki package. Each note the cards are from becomes a deck of its
/// own, named after the note ([repository] knows the names) or as the deck was renamed; [decks] limits them to the cards in these decks.
Future<void> exportCardsToAnki(BuildContext context, CardRepository cards, {NoteRepository? repository, String? source, Set<String>? decks}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final handDecks = await cards.handDecks();
    final meta = await cards.learning.allCardMeta();
    final all = [for (final c in await cards.all(source: source)) if (decks?.contains(CardRepository.groupOf(c, meta, handDecks)) ?? true) c];
    if (all.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('There are no cards to export'))));
      return;
    }
    final names = <String, String>{};
    final info = await cards.decks();
    final groups = {for (final c in all) c.id: CardRepository.groupOf(c, meta, handDecks)};
    for (final id in groups.values.toSet()) {
      final given = info[id]?.name ?? (id.startsWith(CardRepository.handPrefix) ? tr('A deleted deck') : null);
      if (given != null) {
        names[id] = given;
        continue;
      }
      final note = id == CardRepository.graphSource || id == CardRepository.pictureSource || id.startsWith(ankiSourcePrefix) || repository == null ? null : await repository.noteInfo(id);
      final title = note?.title.trim() ?? '';
      names[id] = id.startsWith(ankiSourcePrefix) ? id.substring(ankiSourcePrefix.length) : id == CardRepository.graphSource ? tr('Facts of all notes') : id == CardRepository.pictureSource ? tr('Pictures') : (title.isEmpty ? tr('Untitled') : title);
    }
    final bytes = await ankiPackage([for (final c in all) await ankiCardOf(c, deck: names[groups[c.id]]!, cards: cards)], workDirectory: await getTemporaryDirectory());
    final path = await saveWithDialog(dialogTitle: tr('Export to Anki'), fileName: 'Notation cards.apkg', extension: 'apkg', bytes: bytes);
    if (path == null) return;
    messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Exported {n} cards to {path}', {'n': all.length, 'path': path}))));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not export the cards: {error}', {'error': userMessage(e)})), duration: const Duration(seconds: 8)));
  }
}

/// [review] as a card for Anki; a card of a part of a page takes its picture along, with its covers drawn on (Anki has none).
///
/// A card of covers over a picture is two pictures with the covers drawn on, which every Anki shows. With [occlusionNotes] it goes into an
/// Anki "Image Occlusion" note instead (Anki 23.10 or later draws the covers); that note type was written from Anki's source and has not
/// been opened in a real Anki yet, so it is not the default until it has.
Future<AnkiCard> ankiCardOf(ReviewCard review, {required String deck, required CardRepository cards, bool occlusionNotes = false}) async {
  final card = AnkiCard.of(review, deck: deck);
  final region = RegionCard.of(review.card);
  if (region == null) return card;
  final png = await cards.picture(region.picture);
  if (png == null) return card;
  if (occlusionNotes && !region.reverse && region.ask >= 0 && region.ask < region.masks.length && !RegionCard.isEmptyMask(region.masks[region.ask])) {
    return card.withRegion(region.toMedia(), png).withOcclusion(AnkiOcclusion(image: png, pictureId: region.picture, masks: region.masks, hideAll: region.hideAll, ask: region.ask));
  }
  return card
      .withPictures(
        front: region.reverse ? null : await pictureWithCovers(png, region, front: true),
        back: await pictureWithCovers(png, region, front: false),
      )
      .withRegion(region.toMedia(), png);
}

/// Keeps [read] (the cards of an Anki package) for review, a deck at a time, with their schedules. The cards of a part of a page that
/// this app exported come back as such, with their picture. Returns how many were new.
Future<int> keepImportedCards(CardRepository cards, List<ImportedCard> read) async {
  var added = 0;
  // (a package made by this app has its own deck above the others: that name is not kept)
  String nameOf(String deck) => deck.startsWith('Notation::') ? deck.substring('Notation::'.length) : deck;
  for (final deck in {for (final c in read) nameOf(c.deck)}) {
    final here = <(Flashcard, CardSchedule)>[];
    for (final c in read) {
      if (nameOf(c.deck) != deck) continue;
      final media = c.regionMedia, png = c.picture;
      if (media != null && png != null) {
        // (the picture is named by its bytes: the same one again is the same picture)
        final id = await cards.putPicture(png, width: (media['w'] as num?)?.toInt() ?? 1, height: (media['h'] as num?)?.toInt() ?? 1);
        here.add((Flashcard(c.front, c.back, kind: CardKind.region, media: {...media, 'picture': id}, page: (media['page'] as num?)?.toInt()), c.schedule));
      } else {
        here.add((c.card, c.schedule));
      }
    }
    added += await cards.addScheduled('$ankiSourcePrefix$deck', here);
  }
  return added;
}

/// The source of cards that come from an Anki deck (the rest of it is the deck's name).
const ankiSourcePrefix = 'anki:';

/// Asks for an Anki package and keeps its cards for review, a deck at a time, with the schedule they had in Anki. Returns how many cards
/// were new (the same card imported twice is kept once), or null when nothing was imported.
Future<int?> importCardsFromAnki(BuildContext context, CardRepository cards) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final picked = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['apkg']);
    if (picked.isEmpty) return null;
    final bytes = await picked.first.readAsBytes();
    final read = await readAnkiPackage(bytes, workDirectory: await getTemporaryDirectory());
    if (read.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('There are no cards in this package'))));
      return null;
    }
    final added = await keepImportedCards(cards, read);
    messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Imported {n} new cards ({total} in the package)', {'n': added, 'total': read.length}))));
    return added;
  } on AnkiImportException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text.verbatim(tr(e.message)), duration: const Duration(seconds: 8)));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text.verbatim(tr('Could not import the cards: {error}', {'error': userMessage(e)})), duration: const Duration(seconds: 8)));
  }
  return null;
}
