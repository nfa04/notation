import 'dart:math';
import 'dart:typed_data';

/// The most numbers the table of [matchLines] has (64 MB).
const _tableLimit = 16000000;

/// For each line of [b], the line of [a] it stayed from (the longest run of lines in the same order), or -1.
List<int> matchLines(List<String> a, List<String> b) {
  final out = List<int>.filled(b.length, -1);
  var lo = 0;
  while (lo < a.length && lo < b.length && a[lo] == b[lo]) {
    out[lo] = lo;
    lo++;
  }
  var ea = a.length, eb = b.length;
  while (ea > lo && eb > lo && a[ea - 1] == b[eb - 1]) {
    ea--;
    eb--;
    out[eb] = ea;
  }
  final n = ea - lo, m = eb - lo;
  if (n == 0 || m == 0) return out;
  // (the table is n * m numbers: for a long text that was written over, the lines are matched in order one by one instead, which finds
  // fewer of them but costs no memory)
  if (n * m > _tableLimit) {
    final where = <String, List<int>>{};
    for (var i = n - 1; i >= 0; i--) {
      (where[a[lo + i]] ??= []).add(i);
    }
    var next = 0;
    for (var j = 0; j < m; j++) {
      final spots = where[b[lo + j]];
      if (spots == null) continue;
      while (spots.isNotEmpty && spots.last < next) {
        spots.removeLast();
      }
      if (spots.isEmpty) continue;
      next = spots.removeLast();
      out[lo + j] = lo + next;
      next++;
    }
    return out;
  }
  final width = m + 1;
  final table = Int32List((n + 1) * width);
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      table[i * width + j] = a[lo + i] == b[lo + j] ? table[(i + 1) * width + j + 1] + 1 : max(table[(i + 1) * width + j], table[i * width + j + 1]);
    }
  }
  var i = 0, j = 0;
  while (i < n && j < m) {
    if (a[lo + i] == b[lo + j]) {
      out[lo + j] = lo + i;
      i++;
      j++;
    } else if (table[(i + 1) * width + j] >= table[i * width + j + 1]) {
      i++;
    } else {
      j++;
    }
  }
  return out;
}
