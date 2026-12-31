/// How the cards of a plan stand now.
class CardStats {
  /// Cards never answered.
  final int unseen;

  /// Cards that were answered at least once.
  final int seen;

  /// Cards that are due now.
  final int due;

  /// Cards that were forgotten more than once or are hard to remember (a low ease): the weak spots.
  final int weak;

  const CardStats({this.unseen = 0, this.seen = 0, this.due = 0, this.weak = 0});

  int get total => unseen + seen;
}
