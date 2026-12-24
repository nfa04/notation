/// The page a note's written document is on: the first page of a notebook; in a note made from a PDF, the first of the notebook pages
/// ([nativePages]) that were added after the PDF's last page, of the [pageCount] there are (null when none was added). A canvas has none.
/// [kept] is the page the note keeps for it (see `NoteData.documentPage`), which wins while it is a notebook page of the note.
int? documentPageOf({required bool isBlank, required bool infinite, required Set<int> nativePages, required int pageCount, int? kept}) {
  if (infinite) return null;
  if (isBlank) return 0;
  if (kept != null && kept >= 0 && kept < pageCount && nativePages.contains(kept)) return kept;
  var start = pageCount;
  while (start > 0 && nativePages.contains(start - 1)) {
    start--;
  }
  // (a note that is all added pages has no PDF page to come after: never so, but then the first one)
  return start < pageCount ? start : null;
}
