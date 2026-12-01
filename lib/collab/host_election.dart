/// Who hosts the live session of a note when several devices (or people) have it open: the one with the lowest id. Everyone works it
/// out from the same list, so they all get the same answer without talking to each other. Used by the devices of one person
/// (`device_sync_live.dart`) and by the people of a share (`share_live.dart`).
///
/// [me] is this device's id and [others] the ids of the other participants that are online with the note open (and that are allowed to
/// take part: the caller decides that). Returns null when there are no others: alone with the note, there is nothing to decide, and a
/// session hosted here stays for whoever opens the note next.
String? electHost(String me, Iterable<String> others) {
  if (others.isEmpty) return null;
  return ([me, ...others]..sort()).first;
}
