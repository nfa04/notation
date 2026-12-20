/// A reading of handwriting kept in `ink_reads`: the key of the strokes, the ids of a selection's strokes (comma-separated; empty for
/// a block), and its text or its formula.
typedef InkRead = ({String key, String ids, String? text, String? latex, InkPlace? place});

/// Where a reading lies: the page (zero-based) and the top left corner of its strokes on it. Null for one whose place is not known
/// (a conversion of a selection, or one kept before places were).
typedef InkPlace = ({int page, double top, double left});

/// What an unnamed reader is called: the standard reader without a personal adapter.
const inkReaderPlain = 'glm';

/// Whether a reading made by [stored] is still what the reader in use ([current]) would make: both are tags like `glm` or
/// `glm+lora120-<time of the adapter file>` (see `InkRecognizer.readerTag`); empty is the plain reader (readings kept before the tag existed).
/// Persist only such text tags, never a hash (hashes change at every start).
bool sameInkReader(String? stored, String? current) => ((stored ?? '').isEmpty ? inkReaderPlain : stored!) == ((current ?? '').isEmpty ? inkReaderPlain : current!);
