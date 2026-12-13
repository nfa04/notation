import 'dart:typed_data';

import '../l10n/language.dart';

/// What happened to the profile secret that came out of the keybag of a Notation server account.
enum ProfileAdoption {
  /// The account holds none (a new account made by the admin): nothing to take over.
  none,

  /// This device had no profile and joined the one of the account.
  joined,

  /// This device is in that profile already.
  same,

  /// This device was in another profile; the person said yes, it left it and joined the one of the account.
  replaced,

  /// This device was in another profile and the person kept it.
  kept,
}

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Hands the profile secret of the account's keybag to the device sync, so that a device that signs in joins the person's profile
/// (and reads the same library) with no pairing. A device that already has a profile of its own is not overwritten without
/// asking: [confirmReplace] asks the person (leaving a profile keeps the notes, but ends the sync with its other devices).
Future<ProfileAdoption> adoptServerProfile({
  required Uint8List? secret,
  required Uint8List? current,
  required Future<bool> Function() confirmReplace,
  required Future<void> Function() leave,
  required Future<void> Function(Uint8List secret) join,
}) async {
  if (secret == null) return ProfileAdoption.none;
  if (current == null) {
    await join(secret);
    return ProfileAdoption.joined;
  }
  if (_same(current, secret)) return ProfileAdoption.same;
  if (!await confirmReplace()) return ProfileAdoption.kept;
  await leave();
  await join(secret);
  return ProfileAdoption.replaced;
}

/// The words for the person after a sign-in.
String? adoptionMessage(ProfileAdoption a) => switch (a) {
      ProfileAdoption.joined || ProfileAdoption.replaced => tr('This device joined your profile.'),
      ProfileAdoption.kept => tr('This device keeps its own profile.'),
      _ => null,
    };
