import 'package:notes/lock/note_lock_service.dart';

/// A keystore in memory, and a device that cannot check who is there.
class MapVault implements PassphraseVault {
  final Map<String, String> kept = {};
  @override
  Future<String?> read(String id) async => kept[id];
  @override
  Future<void> write(String id, String s) async => kept[id] = s;
  @override
  Future<void> delete(String id) async => kept.remove(id);
}

class NoDeviceAuth implements DeviceAuth {
  @override
  Future<bool> available() async => false;
  @override
  Future<bool> authenticate(String reason) async => false;
}
