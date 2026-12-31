/// The settings that say who uses this device (see `UserProfile`), for what reads them without the profile itself.
abstract final class ProfileKeys {
  /// The name others see. It is the key the live settings always used, so that a name set before carries over.
  static const name = 'collab_name';
  static const id = 'profile_id';

  /// The ids this device had before another profile was taken over, comma-separated: what was written under them is still the person's own.
  static const formerIds = 'profile_ids_before';
}
