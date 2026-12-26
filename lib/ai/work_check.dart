import 'dart:ui' show Rect;

import '../algebra/checker.dart';
import '../algebra/math_hint.dart';
import '../ink/ink_clusters.dart';
import '../ink/ink_prefetcher.dart' show onlyMaths;
import '../ink/math_marks.dart';
import '../l10n/language.dart';
import 'ai_prompt.dart';
import 'ai_service.dart';
import 'ai_texts.dart';
import 'text_provider.dart';

/// How a line of the person's work turned out. [carried]: right as a step from the line before, but an earlier line is wrong.
enum WorkVerdict { right, wrong, carried, unsure }

/// Who judged a line: the app's maths checker, or a model that was shown a picture of the writing.
enum WorkSource { checker, ai }

/// One line of writing as it goes into the check.
class WorkRow {
  /// Names its strokes (`InkCluster.key`).
  final String key;

  /// Where it is on the page.
  final Rect bounds;

  /// What was read of it as a formula (null: none) and as text (null: none).
  final String? latex, text;

  const WorkRow({required this.key, required this.bounds, this.latex, this.text});

  String get read => latex ?? text ?? '';
}

/// What was found about one line.
class WorkLine {
  /// Its number from the top of the page, from 1.
  final int number;
  final int page;
  final Rect bounds;

  /// The key of its strokes: the mark goes when the line changes.
  final String block;

  /// What was read of it (LaTeX where it is maths).
  final String read;
  final WorkVerdict verdict;

  /// Why, in words (may hold maths between dollar signs); empty for a line that is simply right.
  final String reason;
  final WorkSource source;

  /// False when nothing judged it (no model could be asked and the checker has nothing to say): it gets no mark.
  final bool judged;

  /// The number of the line above it that it does not follow from, when the checker found the step wrong.
  final int? from;

  /// A hint worked out on the device (for a line the checker found wrong): no answer in it.
  final String? hint;

  /// The keys of the lines its verdict rests on: when one of them changes, the mark goes too.
  final Set<String> depends;

  const WorkLine({
    required this.number,
    required this.page,
    required this.bounds,
    required this.block,
    required this.read,
    required this.verdict,
    this.reason = '',
    this.source = WorkSource.checker,
    this.judged = true,
    this.from,
    this.hint,
    this.depends = const {},
  });

  /// What the line of a list says about it.
  String get short => switch (verdict) {
        _ when source == WorkSource.ai && reason.isNotEmpty => reason,
        WorkVerdict.right => tr('Right'),
        WorkVerdict.wrong => from != null ? tr('Does not follow from line {n}', {'n': from}) : tr('Not right'),
        WorkVerdict.carried => tr('Carries on the mistake'),
        WorkVerdict.unsure => tr('Not sure'),
      };

  /// The headline of its popover.
  String get title => switch (verdict) {
        WorkVerdict.right => tr('Line {n} is right', {'n': number}),
        WorkVerdict.wrong => from != null ? tr('Line {n} does not follow from line {m}', {'n': number, 'm': from}) : tr('Line {n} is wrong.', {'n': number}),
        WorkVerdict.carried => tr('Line {n} carries on the mistake', {'n': number}),
        WorkVerdict.unsure => tr('Line {n}: not sure', {'n': number}),
      };

  /// What of it is kept with a conversation: what the list shows and where the line is, not what the marks rest on.
  Map<String, Object?> toJson() => {
        'n': number,
        'p': page,
        'b': [bounds.left, bounds.top, bounds.right, bounds.bottom],
        'k': block,
        't': read,
        'v': verdict.name,
        if (reason.isNotEmpty) 'r': reason,
        's': source.name,
        if (!judged) 'u': true,
        'f': ?from,
      };

  static WorkLine? fromJson(Object? j) {
    if (j is! Map) return null;
    final b = j['b'], verdict = WorkVerdict.values.where((v) => v.name == j['v']).firstOrNull;
    if (verdict == null || j['n'] is! num || j['p'] is! num || b is! List || b.length != 4 || b.any((x) => x is! num)) return null;
    return WorkLine(
      number: (j['n'] as num).toInt(),
      page: (j['p'] as num).toInt(),
      bounds: Rect.fromLTRB((b[0] as num).toDouble(), (b[1] as num).toDouble(), (b[2] as num).toDouble(), (b[3] as num).toDouble()),
      block: '${j['k'] ?? ''}',
      read: '${j['t'] ?? ''}',
      verdict: verdict,
      reason: '${j['r'] ?? ''}',
      source: WorkSource.values.where((s) => s.name == j['s']).firstOrNull ?? WorkSource.ai,
      judged: j['u'] != true,
      from: j['f'] is num ? (j['f'] as num).toInt() : null,
    );
  }
}

/// The result of checking a page (or a part of it).
class WorkResult {
  final List<WorkLine> lines;

  /// What it comes to, in words.
  final String? summary;

  const WorkResult(this.lines, [this.summary]);

  Map<String, Object?> toJson() => {'l': [for (final l in lines) l.toJson()], 's': ?summary};

  static WorkResult? fromJson(Object? j) => j is Map && j['l'] is List
      ? WorkResult([for (final l in j['l'] as List) ?WorkLine.fromJson(l)], j['s'] is String ? j['s'] as String : null)
      : null;

  /// The lines that something judged.
  Iterable<WorkLine> get judged => lines.where((l) => l.judged);

  /// The result as the assistant is told it.
  String asText() => [
        ?summary,
        for (final l in judged)
          'Line ${l.number}: ${l.verdict.name} (${l.source == WorkSource.checker ? 'checked by the app' : 'judged by the AI'}), read as "${l.read}"${l.reason.isEmpty ? '' : '. ${l.reason}'}',
      ].join('\n');
}

/// Checks the handwritten work of a page: the app's maths checker judges what it can, and what is left goes to a model that is shown
/// a picture of the writing, when one can look at pictures and the page may be sent to it. The checker's verdict always wins, and where
/// in doubt the line is "not sure": a wrong mark on right work is worse than none.
class WorkCheck {
  /// The lines of writing of a page, top to bottom (with [area]: only those in it), with what was read of them.
  final Future<List<WorkRow>> Function(int page, Rect? area, AiCancel? cancel) rows;

  /// Other readings of a line (the formula reader looking again): a mistake that one of them does not show is "not sure".
  final Future<List<String>> Function(WorkRow row)? again;

  final AiService? ai;

  /// A picture of [area] of a page.
  final Future<AiImage?> Function(int page, Rect area)? picture;

  /// Whether the writing of the page may go to the model now (a locked note does not go to a service somewhere else).
  final Future<bool> Function()? maySend;

  /// The language (code) the model writes its reasons in.
  final String Function() language;

  WorkCheck({required this.rows, this.again, this.ai, this.picture, this.maySend, String Function()? language}) : language = language ?? (() => AppLanguage.instance.code);

  /// Whether a line was read as [text] that is words, not maths.
  static bool readAsWords(InkCluster line, String? text) => text != null && !onlyMaths(text) && !looksLikeMaths(line, text: text);

  /// The most lines that are checked at once.
  static const maxLines = 60;

  Future<WorkResult> run({required int page, Rect? area, AiCancel? cancel}) async {
    var all = await rows(page, area, cancel);
    if (cancel?.cancelled ?? false) return const WorkResult([]);
    if (all.isEmpty) return WorkResult(const [], tr('There is no writing to check on this page.'));
    all = [...all]..sort((a, b) {
        final c = a.bounds.top.compareTo(b.bounds.top);
        return c != 0 ? c : a.bounds.left.compareTo(b.bounds.left);
      });
    final cut = all.length > maxLines;
    if (cut) all = all.sublist(0, maxLines);
    final number = {for (var i = 0; i < all.length; i++) all[i].key: i + 1};

    final solutions = MathMarker.solutionsOf([for (final r in all) (page: page, key: r.key, rect: r.bounds, latex: r.latex)]);
    final byKey = {for (final r in all) r.key: r};
    final found = <String, WorkLine>{};
    for (final solution in solutions) {
      await _checker(page, [for (final l in solution) byKey[l.key]!], number, found);
    }

    final pending = [for (final r in all) if (!found.containsKey(r.key)) r];
    var noModel = false, failed = false;
    final judged = <int, ({WorkVerdict verdict, String reason})>{};
    var asked = false;
    if (pending.isNotEmpty) {
      final service = ai;
      if (service == null || service.provider?.state != ProviderState.ready || !service.canSeeImages || picture == null || !(await maySend?.call() ?? true)) {
        noModel = true;
      } else {
        try {
          final image = await picture!(page, _around([for (final r in all) r.bounds], area));
          if (image == null) {
            noModel = true;
          } else if (!(cancel?.cancelled ?? false)) {
            final reply = await service.generate(_prompt(service, all, number, found, pending).withImages([image]), cancel: cancel, maxTokens: 1500);
            asked = true;
            judged.addAll(parseReply(reply, {for (final r in pending) number[r.key]!}));
          }
        } on ImagesNotSupported {
          noModel = true;
        } catch (e) {
          asked = true;
          failed = true;
        }
      }
    }

    // the lines the model was asked about, in the order of their solutions, so that "carried" has an earlier mistake to rest on
    for (final solution in solutions) {
      var mistake = false;
      for (final l in solution) {
        final known = found[l.key];
        if (known != null) {
          mistake = mistake || known.verdict == WorkVerdict.wrong;
          continue;
        }
        final row = byKey[l.key]!, n = number[l.key]!;
        var said = judged[n];
        if (said != null && said.verdict == WorkVerdict.carried && !mistake) said = (verdict: WorkVerdict.unsure, reason: said.reason);
        mistake = mistake || said?.verdict == WorkVerdict.wrong;
        found[l.key] = WorkLine(
          number: n,
          page: page,
          bounds: row.bounds,
          block: row.key,
          read: row.read,
          verdict: said?.verdict ?? WorkVerdict.unsure,
          reason: said?.reason ?? '',
          source: WorkSource.ai,
          judged: !noModel && asked,
          depends: said?.verdict == WorkVerdict.carried ? {for (final e in solution.takeWhile((e) => e.key != l.key)) e.key} : const {},
        );
      }
    }

    final lines = [for (final r in all) found[r.key]!];
    final notes = [
      if (noModel && !lines.any((l) => l.judged) && !all.any((r) => r.latex != null))
        tr('Nothing on this page could be checked: it needs the formula model, or an AI model that sees pictures.')
      else if (noModel)
        tr('No AI model that sees pictures can look at this page, so only what the app could work out itself is marked.'),
      if (failed) tr('The AI could not be asked, so the lines the app could not work out are not judged.'),
      if (cut) tr('Only the first {n} lines were checked.', {'n': maxLines}),
    ];
    final judgedLines = lines.where((l) => l.judged).toList();
    return WorkResult(lines, [if (judgedLines.isNotEmpty) summaryOf(judgedLines), ...notes].join(' '));
  }

  /// What the checker says about the lines of one solution, put into [found] for those it has a verdict on.
  Future<void> _checker(int page, List<WorkRow> solution, Map<String, int> number, Map<String, WorkLine> found) async {
    final latex = [for (final r in solution) (r.latex?.trim().isEmpty ?? true) ? null : r.latex];
    if (latex.every((l) => l == null)) return;
    final checks = checkLines(latex);
    int? mistake; // (the first line that is wrong)
    for (var i = 0; i < solution.length; i++) {
      var check = checks[i];
      if (latex[i] == null || check.verdict == null) continue;
      final row = solution[i];
      // (a step that does not hold from the line above may hold from the last line before the mistake: someone went back and did it right)
      final good = mistake == null || mistake == 0 ? null : latex.sublist(0, mistake).lastIndexWhere((l) => l != null);
      final fromGood = good == null || good < 0 ? null : checkLines([latex[good], latex[i]])[1];
      final alone = checkLines([latex[i]])[0];
      var verdict = switch (check.verdict!) {
        Verdict.right || Verdict.rounded => WorkVerdict.right,
        Verdict.wrong => WorkVerdict.wrong,
        // (losing or letting in a solution can be meant, a length that is never negative, say)
        Verdict.lost || Verdict.widened => WorkVerdict.unsure,
      };
      final holdsFromGood = fromGood?.verdict == Verdict.right || fromGood?.verdict == Verdict.rounded;
      var doubtful = false;
      if (verdict != WorkVerdict.right && holdsFromGood && !alone.isProblem) {
        verdict = WorkVerdict.right;
        check = fromGood!;
      } else if (verdict == WorkVerdict.right && mistake != null) {
        // (right in itself, or from before the mistake: just right; right only as a step from what came after it: carried on)
        if (alone.verdict != Verdict.right && alone.verdict != Verdict.rounded && !holdsFromGood) verdict = WorkVerdict.carried;
      }
      if (verdict == WorkVerdict.wrong && again != null) {
        // (the mistake may be in the reading, of this line or of the one above)
        for (final j in [i, if (i > 0 && latex[i - 1] != null && !alone.isProblem) i - 1]) {
          final others = [for (final o in await again!(solution[j])) if (!sameReading(o, latex[j]!)) o];
          if (others.any((o) => !checkLines([...latex]..[j] = o)[i].isProblem)) {
            doubtful = true;
            break;
          }
        }
      }
      if (doubtful) verdict = WorkVerdict.unsure;
      if (verdict == WorkVerdict.wrong) mistake ??= i;
      final step = !alone.isProblem && i > 0 && latex[i - 1] != null && (verdict == WorkVerdict.wrong);
      found[row.key] = WorkLine(
        number: number[row.key]!,
        page: page,
        bounds: row.bounds,
        block: row.key,
        read: latex[i]!,
        verdict: verdict,
        reason: doubtful ? tr('As I read it, this is a mistake, but the writing can be read another way.') : _reason(verdict, check),
        from: step ? number[solution[i - 1].key] : null,
        hint: verdict == WorkVerdict.wrong && check.verdict == Verdict.wrong ? _hint(latex, i, check) : null,
        depends: switch (verdict) {
          WorkVerdict.carried => {for (var j = mistake!; j < i; j++) solution[j].key},
          _ => i > 0 && !alone.isProblem && alone.verdict == null ? {solution[i - 1].key} : const {},
        },
      );
    }
  }

  static String? _hint(List<String?> latex, int i, LineCheck check) {
    try {
      return MathHelp(above: i > 0 ? latex[i - 1] : null, line: latex[i]!, check: check, number: i + 1).hint(1).text;
    } catch (_) {
      return null;
    }
  }

  static String _reason(WorkVerdict verdict, LineCheck c) {
    if (verdict == WorkVerdict.right) return c.verdict == Verdict.rounded ? tr('Right, up to rounding') : '';
    if (verdict == WorkVerdict.carried) return tr('The step itself is right, but it rests on an earlier mistake.');
    final what = switch (c.verdict) {
      Verdict.lost => tr('A solution of the line above is lost'),
      Verdict.widened => tr('This lets in a solution the line above did not have'),
      _ => switch (c.reason) {
          Reason.arithmetic => tr('The sum does not work out'),
          Reason.identity => tr('The two sides are not equal'),
          Reason.derivative => tr('That is not the derivative'),
          Reason.integral => tr('That is not the integral'),
          Reason.limit => tr('That is not the limit'),
          Reason.notSolution => tr('That does not solve the line above'),
          Reason.order => tr('This is not true'),
          Reason.matrix => tr('These matrices are not equal'),
          Reason.shape => tr('The sizes of these matrices do not fit'),
          Reason.singular => tr('This matrix has no inverse'),
          Reason.congruence => tr('These are not congruent'),
          Reason.notEquivalent => tr('These are not equivalent'),
          Reason.units => tr('The units do not fit'),
          Reason.chemistry => tr('The equation is not balanced'),
          _ => tr('This does not follow from the line above'),
        },
    };
    return [
      '$what.',
      ?c.note,
      if (c.counter != null) '\$${c.counter}\$',
    ].join(' ');
  }

  /// The part of the page that is shown to the model: the lines, the width around them and some of what is above (the task).
  static Rect _around(List<Rect> lines, Rect? area) {
    if (area != null) return area;
    final all = lines.reduce((a, b) => a.expandToInclude(b));
    return Rect.fromLTRB(0, all.top > 200 ? all.top - 200 : 0, all.right + 60, all.bottom + 30);
  }

  AiPrompt _prompt(AiService service, List<WorkRow> all, Map<String, int> number, Map<String, WorkLine> found, List<WorkRow> pending) => service.template(AiTask.workCheck).fill({
        'text': [
          for (final r in all)
            '${number[r.key]}: ${r.read.isEmpty ? '(not read)' : r.read.replaceAll(RegExp(r'\s+'), ' ')}'
                '${found[r.key] == null ? '' : ' [checked by the app: ${found[r.key]!.verdict.name}]'}',
        ].join('\n'),
        'lines': pending.map((r) => number[r.key]).join(', '),
        'language': language(),
      }, format: AiTexts.workCheckFormat.fill(), exact: true);

  static final _reply = RegExp(r'^\s*(?:[-*]\s*)?(?:line\s*)?(\d+)\s*\|\s*\**(right|wrong|carried|unsure)\**\s*(?:\|(.*))?$', caseSensitive: false);

  /// The verdicts of [reply] for the lines [asked] about; other numbers and lines that cannot be read are dropped.
  static Map<int, ({WorkVerdict verdict, String reason})> parseReply(String reply, Set<int> asked) {
    final out = <int, ({WorkVerdict verdict, String reason})>{};
    for (final line in reply.split('\n')) {
      final m = _reply.firstMatch(line.trimRight());
      if (m == null) continue;
      final n = int.tryParse(m[1]!);
      if (n == null || !asked.contains(n) || out.containsKey(n)) continue;
      var reason = (m[3] ?? '').trim();
      if (reason.endsWith('|')) reason = reason.substring(0, reason.length - 1).trim();
      if (reason.length > 300) reason = '${reason.substring(0, 300)}...';
      out[n] = (verdict: WorkVerdict.values.byName(m[2]!.toLowerCase()), reason: reason);
    }
    return out;
  }

  /// "Lines 1 to 3 are right. The mistake is in line 4."
  static String summaryOf(List<WorkLine> lines) {
    if (lines.every((l) => l.verdict == WorkVerdict.right)) return lines.length == 1 ? tr('The line is right.') : tr('All {n} lines are right.', {'n': lines.length});
    final start = lines.takeWhile((l) => l.verdict == WorkVerdict.right).toList();
    final wrong = [for (final l in lines) if (l.verdict == WorkVerdict.wrong) l.number];
    final unsure = lines.where((l) => l.verdict == WorkVerdict.unsure).length;
    return [
      if (start.length == 1) tr('Line {n} is right.', {'n': start.single.number}),
      if (start.length > 1) tr('Lines {a} to {b} are right.', {'a': start.first.number, 'b': start.last.number}),
      if (wrong.length == 1) tr('The mistake is in line {n}.', {'n': wrong.single}),
      if (wrong.length > 1) tr('There are mistakes in lines {list}.', {'list': wrong.join(', ')}),
      if (unsure > 0) trCount(unsure, '1 line could not be judged.', '{n} lines could not be judged.'),
    ].join(' ');
  }
}
