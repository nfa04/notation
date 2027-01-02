/// The keys of a deck that is given to other people (see `DeckShare`).
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// The id of the published deck of [group]: the same on every device, and it does not say which note it is.
String deckBundleId(String group) => 'd${sha1.convert(utf8.encode(group)).toString().substring(0, 20)}';
