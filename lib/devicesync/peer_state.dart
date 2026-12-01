/// What is known of another device of the profile.
class PeerState {
  final String id;
  String name;

  /// It is in the room now (it was heard from lately).
  bool online = false;
  DateTime? seen;
  bool syncing = false;
  DateTime? lastSync;
  String? problem;

  /// The notes it has open on its screen (it said so in the room).
  Set<String> open = const {};

  /// Whether it syncs its notes now (it said so in the room; an older app does not say, and does): a device that is only in the room
  /// for a note it works on live, with the automatic sync off, does not.
  bool syncs = true;

  /// A browser that was connected for a while only: the list drops it by itself when it was not seen for an hour.
  bool temporary = false;

  PeerState(this.id, this.name);

  /// It is not in the room any more (it said so, went silent, or the connection to the room broke): what it had open is not known.
  void away() {
    online = false;
    open = const {};
  }
}
