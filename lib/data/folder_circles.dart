/// Two devices that move folders at the same time can put each into the other (A in B in A): the folders are then in no tree and the lists do
/// not show them. The folders to be put at the top level so that there is no such circle in [parents] (id -> the folder it is in): in each
/// the one with the smallest id, so that every device cuts it at the same place whichever folder it starts from. (Each folder has one
/// parent, so a folder is in at most one circle.)
Set<String> folderCuts(Map<String, String?> parents) {
  final cuts = <String>{};
  final done = <String>{};
  for (final start in parents.keys) {
    final walk = <String>[];
    String? at = start;
    while (at != null && !done.contains(at)) {
      done.add(at);
      walk.add(at);
      at = parents[at];
    }
    final from = at == null ? -1 : walk.indexOf(at);
    if (from < 0) continue; // (it ends, or runs into what was looked at before)
    cuts.add(walk.sublist(from).reduce((a, b) => a.compareTo(b) <= 0 ? a : b));
  }
  return cuts;
}
