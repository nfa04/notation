/// A reading of handwriting kept in `ink_reads`: the key of the strokes, the ids of a selection's strokes (comma-separated; empty for
/// a block), and its text or its formula.
typedef InkRead = ({String key, String ids, String? text, String? latex, InkPlace? place});

/// Where a reading lies: the page (zero-based) and the top left corner of its strokes on it. Null for one whose place is not known
/// (a conversion of a selection, or one kept before places were).
typedef InkPlace = ({int page, double top, double left});
