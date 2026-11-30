/// A whole number read from the database. In a browser SQLite hands a number past 2^53 over as a BigInt - which is no `int` there - and
/// the hashes of texts (see `NoteSorter.hashOf`) are 63 bits wide. It is rounded to what a number of the browser can hold, as the hash
/// itself is made there, so that the two still compare equal; on every other platform nothing changes.
int wholeNumber(Object? value) => switch (value) {
      int() => value,
      BigInt() => value.toInt(),
      num() => value.toInt(),
      _ => throw TypeError(),
    };

/// A number with a fraction read from the database (a REAL column). In the WebAssembly build of the web version a whole value (a
/// font size of 16, a box 140 high) comes from the browser's SQLite as an `int`, which is no `double` there (as it is in JavaScript).
double realNumber(Object? value) => switch (value) {
      double() => value,
      num() => value.toDouble(),
      _ => throw TypeError(),
    };
