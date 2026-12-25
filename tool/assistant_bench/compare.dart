// Compares two runs of the assistant benchmark: dart run tool/assistant_bench/compare.dart before.json after.json
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

typedef _Case = Map<String, dynamic>;

/// The value [share] of the way up [values] (0.5: the median), in seconds; '-' with nothing to take it from.
String _seconds(List<_Case> cases, double share) {
  final values = [for (final c in cases) if (c['firstTextMs'] case final int ms) ms]..sort();
  if (values.isEmpty) return '-';
  return (values[((values.length - 1) * share).round()] / 1000).toStringAsFixed(1);
}

String _passed(List<_Case> cases) => '${cases.where((c) => c['passed'] == true).length}/${cases.length}';

int _sent(List<_Case> cases) => cases.fold(0, (sum, c) => sum + ((c['sentChars'] as int?) ?? 0));

void main(List<String> args) {
  if (args.length != 2) {
    print('Usage: dart run tool/assistant_bench/compare.dart before.json after.json');
    exit(64);
  }
  final files = [for (final a in args) jsonDecode(File(a).readAsStringSync()) as _Case];
  final runs = [for (final f in files) (f['cases'] as List).cast<_Case>()];
  for (final (i, f) in files.indexed) {
    print('${i == 0 ? 'before' : 'after '}: ${f['model']}, ${f['commit']}, ${f['date']}, size ${f['size']}');
  }
  // (only the cases both have, so that the sums are of the same work)
  final both = {for (final c in runs[0]) c['id']}.intersection({for (final c in runs[1]) c['id']});
  final kinds = <String>{for (final c in runs[1]) if (both.contains(c['id'])) c['kind'] as String};
  print('\n${'kind'.padRight(18)}${'passed'.padRight(16)}${'first text, median s'.padRight(24)}${'first text, p90 s'.padRight(22)}characters sent');
  for (final kind in [...kinds, 'all']) {
    final pair = [for (final r in runs) [for (final c in r) if (both.contains(c['id']) && (kind == 'all' || c['kind'] == kind)) c]];
    String two(String Function(List<_Case>) of) => '${of(pair[0])} -> ${of(pair[1])}';
    print('${kind.padRight(18)}${two(_passed).padRight(16)}${two((c) => _seconds(c, 0.5)).padRight(24)}${two((c) => _seconds(c, 0.9)).padRight(22)}${two((c) => '${_sent(c)}')}');
  }
  print('\nChanged:');
  for (final id in both) {
    final pair = [for (final r in runs) [for (final c in r) if (c['id'] == id) c]];
    final share = [for (final p in pair) p.where((c) => c['passed'] == true).length / p.length];
    if (share[0] == share[1]) continue;
    final why = {for (final c in pair[1]) ...(c['why'] as List).cast<String>()}.join('; ');
    print('  ${share[1] > share[0] ? 'better' : 'WORSE '}  $id  ${_passed(pair[0])} -> ${_passed(pair[1])}${why.isEmpty ? '' : '  ($why)'}');
  }
}
