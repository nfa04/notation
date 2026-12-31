import 'package:intl/intl.dart';

/// Formats an ICU MessageFormat template using CLDR plural rules from `package:intl`.
///
/// Supported syntax:
/// - Simple placeholders: `{name}`
/// - Plurals: `{n, plural, =0{none} =1{one} zero{...} one{...} two{...} few{...} many{...} other{...}}`
///   with unquoted `#` replaced by the formatted count inside the chosen branch.
/// - Selects: `{kind, select, note{Note} folder{Folder} other{Item}}`
/// - Nested `plural` / `select` blocks and `{placeholders}` inside branches.
/// - Apostrophe escaping: `''` produces a literal `'`; `'` before `{`, `}`, or `#` (inside a plural)
///   quotes those characters until the next single `'`. Ordinary contractions like `Don't` are left intact.
///
/// If a template is malformed or missing an argument, formatting degrades gracefully without throwing.
String formatIcuMessage(String template, {required String locale, Map<String, Object?> args = const {}}) {
  if (!template.contains('{')) return template;
  final out = StringBuffer();
  _renderSegment(template, 0, template.length, locale: locale, args: args, pluralCount: null, out: out);
  return out.toString();
}

/// Returns true when [template] is syntactically valid ICU MessageFormat.
///
/// Checks balanced braces, valid `plural` / `select` keywords, non-empty branch selectors,
/// and presence of a mandatory `other` branch in every `plural` or `select` block.
bool validateIcuMessage(String template) {
  if (!template.contains('{') && !template.contains('}')) return true;
  final result = _validateSegment(template, 0, template.length, inBranch: false);
  return result.valid && result.end == template.length;
}

/// Extracts all argument names referenced in [template] (top-level and nested inside branches).
Set<String> icuPlaceholders(String template) {
  if (!template.contains('{')) return const {};
  final names = <String>{};
  _collectPlaceholders(template, 0, template.length, names);
  return names;
}

/// Returns true when [s] has balanced ICU plural/select structure and a valid `other` branch.
bool _isValidIdentifier(String s) {
  if (s.isEmpty) return false;
  final first = s.codeUnitAt(0);
  final okFirst = (first >= 65 && first <= 90) || (first >= 97 && first <= 122) || first == 95;
  if (!okFirst) return false;
  for (var i = 1; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    final ok = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95;
    if (!ok) return false;
  }
  return true;
}

int _skipWs(String s, int i, int end) {
  while (i < end) {
    final c = s.codeUnitAt(i);
    if (c == 32 || c == 9 || c == 10 || c == 13) {
      i++;
    } else {
      break;
    }
  }
  return i;
}

/// Finds the matching `}` for an opening `{` at [openIndex], respecting ICU apostrophe quoting.
/// Returns -1 if unmatched.
int _findMatchingBrace(String s, int openIndex, int end) {
  var depth = 0;
  var i = openIndex;
  while (i < end) {
    final c = s.codeUnitAt(i);
    if (c == 39) {
      if (i + 1 < end && s.codeUnitAt(i + 1) == 39) {
        i += 2;
        continue;
      }
      if (i + 1 < end) {
        final next = s.codeUnitAt(i + 1);
        if (next == 123 || next == 125 || next == 35) {
          i += 2;
          while (i < end) {
            if (s.codeUnitAt(i) == 39) {
              if (i + 1 < end && s.codeUnitAt(i + 1) == 39) {
                i += 2;
                continue;
              }
              i++;
              break;
            }
            i++;
          }
          continue;
        }
      }
      i++;
      continue;
    }
    if (c == 123) {
      depth++;
    } else if (c == 125) {
      depth--;
      if (depth == 0) return i;
    }
    i++;
  }
  return -1;
}

class _BranchSlice {
  final String selector;
  final int start;
  final int end;
  const _BranchSlice(this.selector, this.start, this.end);
}

class _ParsedBlock {
  final String name;
  final String? kind; // null => simple placeholder, else 'plural' | 'select'
  final List<_BranchSlice> branches;
  const _ParsedBlock(this.name, this.kind, this.branches);
}

/// Parses the contents inside `{ ... }` (range `[start, end)`). Returns null if malformed.
_ParsedBlock? _parseBlock(String s, int start, int end) {
  var i = _skipWs(s, start, end);
  final nameStart = i;
  while (i < end) {
    final c = s.codeUnitAt(i);
    if (c == 44 || c == 32 || c == 9 || c == 10 || c == 13) break;
    i++;
  }
  final name = s.substring(nameStart, i);
  if (!_isValidIdentifier(name)) return null;
  i = _skipWs(s, i, end);
  if (i == end) return _ParsedBlock(name, null, const []);
  if (s.codeUnitAt(i) != 44) return null; // ','
  i = _skipWs(s, i + 1, end);
  final kindStart = i;
  while (i < end) {
    final c = s.codeUnitAt(i);
    if (c == 44 || c == 32 || c == 9 || c == 10 || c == 13) break;
    i++;
  }
  final kind = s.substring(kindStart, i);
  if (kind != 'plural' && kind != 'select') return null;
  i = _skipWs(s, i, end);
  if (i >= end || s.codeUnitAt(i) != 44) return null;
  i++;

  final branches = <_BranchSlice>[];
  while (true) {
    i = _skipWs(s, i, end);
    if (i >= end) break;
    final selStart = i;
    while (i < end) {
      final c = s.codeUnitAt(i);
      if (c == 123 || c == 32 || c == 9 || c == 10 || c == 13) break;
      i++;
    }
    final selector = s.substring(selStart, i);
    if (selector.isEmpty) return null;
    if (kind == 'plural' && !_isValidPluralSelector(selector)) return null;
    i = _skipWs(s, i, end);
    if (i >= end || s.codeUnitAt(i) != 123) return null;
    final close = _findMatchingBrace(s, i, end);
    if (close < 0) return null;
    branches.add(_BranchSlice(selector, i + 1, close));
    i = close + 1;
  }
  if (branches.isEmpty) return null;
  if (!branches.any((b) => b.selector == 'other')) return null;
  return _ParsedBlock(name, kind, branches);
}

bool _isValidPluralSelector(String selector) {
  switch (selector) {
    case 'zero':
    case 'one':
    case 'two':
    case 'few':
    case 'many':
    case 'other':
      return true;
    default:
      if (selector.startsWith('=') && selector.length > 1) {
        return num.tryParse(selector.substring(1)) != null;
      }
      return false;
  }
}

void _renderSegment(
  String s,
  int start,
  int end, {
  required String locale,
  required Map<String, Object?> args,
  required String? pluralCount,
  required StringBuffer out,
}) {
  var i = start;
  while (i < end) {
    final c = s.codeUnitAt(i);
    if (c == 39) {
      // Single quote handling per ICU MessageFormat (with safe contractions).
      if (i + 1 < end && s.codeUnitAt(i + 1) == 39) {
        out.write("'");
        i += 2;
        continue;
      }
      if (i + 1 < end) {
        final next = s.codeUnitAt(i + 1);
        final startsQuote = next == 123 || next == 125 || (pluralCount != null && next == 35);
        if (startsQuote) {
          i++;
          while (i < end) {
            if (s.codeUnitAt(i) == 39) {
              if (i + 1 < end && s.codeUnitAt(i + 1) == 39) {
                out.write("'");
                i += 2;
                continue;
              }
              i++;
              break;
            }
            out.writeCharCode(s.codeUnitAt(i));
            i++;
          }
          continue;
        }
      }
      out.write("'");
      i++;
      continue;
    }
    if (c == 35 && pluralCount != null) {
      out.write(pluralCount);
      i++;
      continue;
    }
    if (c == 123) {
      final close = _findMatchingBrace(s, i, end);
      if (close < 0) {
        out.write(s.substring(i, end));
        return;
      }
      final block = _parseBlock(s, i + 1, close);
      if (block == null) {
        out.write(s.substring(i, close + 1));
        i = close + 1;
        continue;
      }
      if (block.kind == null) {
        if (args.containsKey(block.name)) {
          out.write('${args[block.name]}');
        } else {
          out.write(s.substring(i, close + 1));
        }
        i = close + 1;
        continue;
      }
      if (block.kind == 'plural') {
        final raw = args[block.name];
        final count = raw is num ? raw : (raw == null ? null : num.tryParse('$raw'));
        if (count == null) {
          out.write(s.substring(i, close + 1));
          i = close + 1;
          continue;
        }
        final chosen = _pickPluralBranch(block.branches, count, locale);
        final formattedCount = count is double && count == count.roundToDouble() ? count.toInt().toString() : count.toString();
        _renderSegment(s, chosen.start, chosen.end, locale: locale, args: args, pluralCount: formattedCount, out: out);
        i = close + 1;
        continue;
      }
      if (block.kind == 'select') {
        final value = args.containsKey(block.name) ? '${args[block.name]}' : '';
        _BranchSlice? chosen;
        for (final b in block.branches) {
          if (b.selector == value) {
            chosen = b;
            break;
          }
        }
        chosen ??= block.branches.firstWhere((b) => b.selector == 'other');
        _renderSegment(s, chosen.start, chosen.end, locale: locale, args: args, pluralCount: pluralCount, out: out);
        i = close + 1;
        continue;
      }
    }
    out.writeCharCode(c);
    i++;
  }
}

_BranchSlice _pickPluralBranch(List<_BranchSlice> branches, num count, String locale) {
  for (final b in branches) {
    if (b.selector.startsWith('=')) {
      final exact = num.tryParse(b.selector.substring(1));
      if (exact != null && exact == count) return b;
    }
  }
  _BranchSlice? zero, one, two, few, many, other;
  for (final b in branches) {
    switch (b.selector) {
      case 'zero':
        zero = b;
      case 'one':
        one = b;
      case 'two':
        two = b;
      case 'few':
        few = b;
      case 'many':
        many = b;
      case 'other':
        other = b;
    }
  }
  final fallback = other!;
  // Normalize BCP-47 hyphen to underscore for package:intl plural rules lookup.
  final normLocale = locale.replaceAll('-', '_');
  return Intl.pluralLogic<_BranchSlice>(
    count,
    locale: normLocale,
    zero: zero,
    one: one,
    two: two,
    few: few,
    many: many,
    other: fallback,
  );
}

({bool valid, int end}) _validateSegment(String s, int start, int end, {required bool inBranch}) {
  var i = start;
  while (i < end) {
    final c = s.codeUnitAt(i);
    if (c == 39) {
      if (i + 1 < end && s.codeUnitAt(i + 1) == 39) {
        i += 2;
        continue;
      }
      if (i + 1 < end) {
        final next = s.codeUnitAt(i + 1);
        if (next == 123 || next == 125 || next == 35) {
          i += 2;
          var closed = false;
          while (i < end) {
            if (s.codeUnitAt(i) == 39) {
              if (i + 1 < end && s.codeUnitAt(i + 1) == 39) {
                i += 2;
                continue;
              }
              i++;
              closed = true;
              break;
            }
            i++;
          }
          if (!closed) return (valid: false, end: i);
          continue;
        }
      }
      i++;
      continue;
    }
    if (c == 123) {
      final close = _findMatchingBrace(s, i, end);
      if (close < 0) return (valid: false, end: i);
      final block = _parseBlock(s, i + 1, close);
      if (block == null) return (valid: false, end: i);
      if (block.kind != null) {
        for (final b in block.branches) {
          final inner = _validateSegment(s, b.start, b.end, inBranch: true);
          if (!inner.valid || inner.end != b.end) return (valid: false, end: inner.end);
        }
      }
      i = close + 1;
      continue;
    }
    if (c == 125) {
      if (inBranch) return (valid: true, end: i);
      return (valid: false, end: i);
    }
    i++;
  }
  return (valid: true, end: i);
}

void _collectPlaceholders(String s, int start, int end, Set<String> names) {
  var i = start;
  while (i < end) {
    final c = s.codeUnitAt(i);
    if (c == 39) {
      if (i + 1 < end && s.codeUnitAt(i + 1) == 39) {
        i += 2;
        continue;
      }
      if (i + 1 < end) {
        final next = s.codeUnitAt(i + 1);
        if (next == 123 || next == 125 || next == 35) {
          i += 2;
          while (i < end) {
            if (s.codeUnitAt(i) == 39) {
              if (i + 1 < end && s.codeUnitAt(i + 1) == 39) {
                i += 2;
                continue;
              }
              i++;
              break;
            }
            i++;
          }
          continue;
        }
      }
      i++;
      continue;
    }
    if (c == 123) {
      final close = _findMatchingBrace(s, i, end);
      if (close < 0) return;
      final block = _parseBlock(s, i + 1, close);
      if (block != null) {
        names.add(block.name);
        for (final b in block.branches) {
          _collectPlaceholders(s, b.start, b.end, names);
        }
      }
      i = close + 1;
      continue;
    }
    i++;
  }
}
