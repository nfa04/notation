/// Ids for rows that several devices make on their own.
library;

import 'dart:math';

final _random = Random.secure();

/// A new random id (never one made from the contents or a hash: two devices must not make the same by chance, and a hash would differ
/// from run to run): the time and 64 random bits.
String newTimedId() => '${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}-${List.generate(8, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
