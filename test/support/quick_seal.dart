import 'package:notes/lock/lock_crypto.dart';

/// The key function of a sealed backup at its lowest cost, for tests that are not about its strength.
const quickSealKdf = LockKdf.argon2id(memoryKiB: 1024, iterations: 1, parallelism: 1);
