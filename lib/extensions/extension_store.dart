import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../net/extra_roots.dart';
import 'store_defaults.dart';

/// Why the store could not be used (the text is shown to the person).
class StoreException implements Exception {
  /// The English text, with `{places}` for [args] (the app translates it, then fills the places).
  final String message;
  final Map<String, Object?>? args;
  const StoreException(this.message, [this.args]);

  @override
  String toString() => args == null ? message : args!.entries.fold(message, (m, e) => m.replaceAll('{${e.key}}', '${e.value}'));
}

/// An extension as the store's catalogue lists it. These are claims: the zip's own manifest is what counts when it is installed.
class StoreEntry {
  static final idPattern = RegExp(r'^[a-z0-9][a-z0-9._-]{1,62}[a-z0-9]$');
  final String id, name, version, author, summary, description, category, updated, sha256, logoSha256;

  /// Hashes of the manifest and of the script as the store reviewed them (the app compares them with what it unpacks).
  final String manifestSha256, mainSha256;

  /// Hashes of the package's other files the app loads (modules, which run before the main script, and template files), by their path
  /// in the package. An entry without them (signed before the store listed them) only matches a package that has no such files.
  final Map<String, String> filesSha256;
  final List<String> tags, permissions, hosts;
  final int size;

  const StoreEntry({
    required this.id,
    required this.name,
    required this.version,
    required this.author,
    required this.summary,
    required this.description,
    required this.category,
    required this.updated,
    required this.sha256,
    required this.logoSha256,
    required this.manifestSha256,
    required this.mainSha256,
    this.filesSha256 = const {},
    required this.tags,
    required this.permissions,
    required this.hosts,
    required this.size,
  });

  static final _hash = RegExp(r'^[0-9a-f]{64}$');

  factory StoreEntry.fromJson(Object? json) {
    if (json is! Map) throw const StoreException('The store sent an entry that is not an object.');
    String text(String key, {int max = 4000, bool required = false}) {
      final v = json[key];
      if (v == null && !required) return '';
      if (v is! String || v.length > max || (required && v.isEmpty)) throw StoreException('The store sent a bad "{key}".', {'key': key});
      return v;
    }

    List<String> list(String key, int max) {
      final v = json[key] ?? const [];
      if (v is! List || v.length > max || v.any((e) => e is! String || e.length > 253)) throw StoreException('The store sent a bad "{key}".', {'key': key});
      return v.cast<String>();
    }

    final id = text('id', max: 64, required: true);
    if (!idPattern.hasMatch(id) || id.contains('..')) throw const StoreException('The store sent an entry with a bad id.');
    final size = json['size'];
    if (size is! int || size <= 0 || size > maxZipBytes) throw const StoreException('The store sent a bad size.');
    final sha = text('sha256', max: 64, required: true), logoSha = text('logoSha256', max: 64, required: true);
    final manifestSha = text('manifestSha256', max: 64, required: true), mainSha = text('mainSha256', max: 64, required: true);
    if (!_hash.hasMatch(sha) || !_hash.hasMatch(logoSha) || !_hash.hasMatch(manifestSha) || !_hash.hasMatch(mainSha)) throw const StoreException('The store sent a bad hash.');
    final filesJson = json['filesSha256'] ?? const [];
    final files = <String, String>{};
    if (filesJson is! List || filesJson.length > 40) throw const StoreException('The store sent a bad "{key}".', {'key': 'filesSha256'});
    for (final f in filesJson) {
      final file = f is Map ? f['file'] : null, hash = f is Map ? f['sha256'] : null;
      if (file is! String || file.isEmpty || file.length > 100 || hash is! String || !_hash.hasMatch(hash) || files.containsKey(file)) {
        throw const StoreException('The store sent a bad "{key}".', {'key': 'filesSha256'});
      }
      files[file] = hash;
    }
    return StoreEntry(
      id: id,
      name: text('name', max: 60, required: true),
      version: text('version', max: 20, required: true),
      author: text('author', max: 80),
      summary: text('summary', max: 140, required: true),
      description: text('description'),
      category: text('category', max: 20),
      updated: text('updated', max: 10),
      sha256: sha,
      logoSha256: logoSha,
      manifestSha256: manifestSha,
      mainSha256: mainSha,
      filesSha256: files,
      tags: list('tags', 8),
      permissions: list('permissions', 40),
      hosts: list('hosts', 10),
      size: size,
    );
  }

  static const maxZipBytes = 2 << 20;
  static const maxLogoBytes = 200 << 10;
}

/// An extension (and, if [versions] is not empty, only those versions of it) the store's signed head says must no longer run.
class StoreRevocation {
  final String id;

  /// The versions that are revoked; empty: every version.
  final List<String> versions;
  const StoreRevocation(this.id, [this.versions = const []]);

  bool covers(String id, String version) => this.id == id && (versions.isEmpty || versions.contains(version));

  Map<String, Object?> toJson() => {'id': id, if (versions.isNotEmpty) 'versions': versions};

  /// A name alone, or `{"id": ..., "versions": [...]}`; null if it is neither.
  static StoreRevocation? tryParse(Object? json) {
    if (json is String) return StoreEntry.idPattern.hasMatch(json) ? StoreRevocation(json) : null;
    if (json is! Map) return null;
    final id = json['id'], v = json['versions'] ?? const [];
    if (id is! String || !StoreEntry.idPattern.hasMatch(id) || v is! List || v.length > 50 || v.any((e) => e is! String || e.length > 20)) return null;
    return StoreRevocation(id, v.cast<String>());
  }
}

/// The signing keys beyond the ones built into the app that this store handed over (each signed by a key that was trusted at the time),
/// and the number of the first head signed by one of them: from then on the built-in keys are no longer accepted for newer heads.
class StoreTrust {
  final List<String> keys;
  final int? retireBaseAfter;
  const StoreTrust([this.keys = const [], this.retireBaseAfter]);

  Map<String, Object?> toJson() => {'keys': keys, if (retireBaseAfter != null) 'retireBaseAfter': retireBaseAfter};

  static StoreTrust fromJson(Object? json) {
    if (json is! Map) return const StoreTrust();
    final k = json['keys'], r = json['retireBaseAfter'];
    return StoreTrust(k is List ? [for (final e in k) if (e is String) e] : const [], r is int ? r : null);
  }
}

/// A page of the catalogue: some entries (already checked), how many match in all, and the number that only goes up.
class StorePage {
  final int sequence;
  final int total;
  final List<StoreEntry> entries;

  /// What the signed head revokes (the whole list, as of this head).
  final List<StoreRevocation> revoked;

  /// Category names and how many extensions each has (whole store, unsigned: only used to offer filters).
  final Map<String, int> categories;
  const StorePage(this.sequence, this.total, this.entries, this.categories, [this.revoked = const []]);
}

/// Remembers the highest numbers seen (the store's, and each extension's own), so that an old (once genuine) answer cannot be played back.
abstract class StoreMemory {
  Future<int> lastSequence(String store);
  Future<void> remember(String store, int sequence);

  /// The keys this store handed over (see [StoreTrust]).
  Future<StoreTrust> trust(String store);
  Future<void> rememberTrust(String store, StoreTrust trust);
}

class MemoryStoreMemory implements StoreMemory {
  final Map<String, int> _seen = {};
  final Map<String, StoreTrust> _trust = {};
  @override
  Future<StoreTrust> trust(String store) async => _trust[store] ?? const StoreTrust();
  @override
  Future<void> rememberTrust(String store, StoreTrust trust) async => _trust[store] = trust;
  @override
  Future<int> lastSequence(String store) async => _seen[store] ?? 0;
  @override
  Future<void> remember(String store, int sequence) async => _seen[store] = sequence;
}

/// Keeps the number in a small file in the app's folder.
class FileStoreMemory implements StoreMemory {
  Future<File> _file() async => File(p.join((await getApplicationSupportDirectory()).path, 'extension_store.json'));

  Future<Map<String, Object?>> _read() async {
    try {
      final f = await _file();
      if (!await f.exists()) return {};
      return (jsonDecode(await f.readAsString()) as Map).cast<String, Object?>();
    } catch (_) {
      return {};
    }
  }

  @override
  Future<int> lastSequence(String store) async {
    final v = (await _read())[store];
    return v is int ? v : 0;
  }

  @override
  Future<StoreTrust> trust(String store) async => StoreTrust.fromJson((await _read())['$store#trust']);

  @override
  Future<void> rememberTrust(String store, StoreTrust trust) async {
    final all = await _read();
    all['$store#trust'] = trust.toJson();
    await (await _file()).writeAsString(jsonEncode(all), flush: true);
  }

  @override
  Future<void> remember(String store, int sequence) async {
    final all = await _read();
    all[store] = sequence;
    await (await _file()).writeAsString(jsonEncode(all), flush: true);
  }
}

/// Which store the person uses: the built-in one, or one they chose (an address and the public key its catalogue is signed with).
/// A chosen store has to bring its own key: the built-in key says nothing about someone else's catalogue, and without a key there would be nothing
/// to tell a real catalogue from a forged one.
class StoreSource {
  final String address;
  final String publicKey;
  const StoreSource(this.address, this.publicKey);

  static const builtIn = StoreSource('', '');

  bool get isBuiltIn => address.isEmpty;

  Uri get uri => Uri.parse(isBuiltIn ? extensionStoreAddress : address);
  List<String> get keys => isBuiltIn ? extensionStorePublicKeys : [publicKey];

  /// Null when [address] and [key] are fine to use, otherwise what is wrong (in words for the person).
  static String? problem(String address, String key) {
    final u = Uri.tryParse(address.trim());
    if (u == null || u.scheme != 'https' || u.host.isEmpty || u.hasQuery || u.hasFragment || u.userInfo.isNotEmpty || (u.path.isNotEmpty && u.path != '/')) {
      return 'The address must be like https://store.example.org (https, no path).';
    }
    try {
      if (base64.decode(key.trim()).length != 32) return 'The public key must be the 32 bytes of an Ed25519 key, in base64.';
    } catch (_) {
      return 'The public key must be the 32 bytes of an Ed25519 key, in base64.';
    }
    return null;
  }

  static Future<File> _file() async => File(p.join((await getApplicationSupportDirectory()).path, 'extension_store_source.json'));

  static Future<StoreSource> load() async {
    if (kIsWeb) return builtIn;
    try {
      final f = await _file();
      if (!await f.exists()) return builtIn;
      final m = jsonDecode(await f.readAsString()) as Map;
      final a = '${m['address']}', k = '${m['key']}';
      return problem(a, k) == null ? StoreSource(a.trim(), k.trim()) : builtIn;
    } catch (_) {
      return builtIn;
    }
  }

  /// Saves [source]; the built-in one removes the file.
  static Future<void> save(StoreSource source) async {
    final f = await _file();
    if (source.isBuiltIn) {
      if (await f.exists()) await f.delete();
      return;
    }
    await f.writeAsString(jsonEncode({'address': source.address, 'key': source.publicKey}), flush: true);
  }
}

/// Gets [url] and at most [maxBytes] of it. Only https, no redirects (the store's own addresses never redirect, and one that did could
/// send the app somewhere the signature says nothing about), and an answer bigger than allowed is cut off rather than read to the end.
typedef StoreFetch = Future<Uint8List> Function(Uri url, int maxBytes);

Future<Uint8List> fetchLimited(Uri url, int maxBytes) async {
  if (url.scheme != 'https') throw const StoreException('The store must be reached over https.');
  await trustBundledRoots();
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 30),
    followRedirects: false,
    validateStatus: (s) => s == 200,
    responseType: ResponseType.stream,
    headers: {'User-Agent': 'Notation'},
  ));
  if (!kIsWeb) {
    dio.httpClientAdapter = IOHttpClientAdapter(createHttpClient: () {
      if (extensionStoreCertFile.isEmpty) return HttpClient()..autoUncompress = true;
      return HttpClient(context: SecurityContext(withTrustedRoots: true)..setTrustedCertificates(extensionStoreCertFile));
    });
  }
  try {
    final r = await dio.getUri<ResponseBody>(url);
    final length = int.tryParse(r.headers.value('content-length') ?? '');
    if (length != null && length > maxBytes) throw const StoreException('The store sent more than it should.');
    final out = BytesBuilder(copy: false);
    await for (final chunk in r.data!.stream) {
      out.add(chunk);
      if (out.length > maxBytes) throw const StoreException('The store sent more than it should.');
    }
    return out.takeBytes();
  } on DioException catch (e) {
    final code = e.response?.statusCode;
    throw code == null ? const StoreException('The store could not be reached.') : StoreException('The store answered with error {code}.', {'code': code});
  }
}

/// Talks to a store: reads pages of the catalogue, checks their signatures, and fetches logos and zips, checking each against its entry.
///
/// Every entry is signed on its own, and the store's number (the "head") is signed too; the head also lists every entry's hash, so the set is
/// signed as well: an entry that was removed or replaced cannot be served again. The server (and its database) only hold copies of
/// signed text, so a taken-over one can leave things out but cannot change what an entry says.
class ExtensionStoreClient {
  /// What is mixed into what is signed (the store's `Catalogue::ENTRY_DOMAIN` and `HEAD_DOMAIN`): a signature for one kind never passes for the other.
  static const entryDomain = 'notation-extension-store-entry-v2\n';
  static const headDomain = 'notation-extension-store-head-v2\n';

  /// What is signed for a next key: this, then the key in base64. Made by a key that is trusted now, so that a taken-over server cannot add one.
  static const nextKeyDomain = 'notation-extension-store-next-key-v1\n';
  static const maxExtraKeys = 4;
  static const maxPageBytes = 2 << 20;
  static const pageSize = 24;

  final Uri base;
  final StoreFetch fetch;
  final List<String> publicKeys;
  final StoreMemory memory;

  ExtensionStoreClient({Uri? base, this.fetch = fetchLimited, this.publicKeys = extensionStorePublicKeys, StoreMemory? memory})
      : base = base ?? Uri.parse(extensionStoreAddress),
        memory = memory ?? (kIsWeb ? MemoryStoreMemory() : FileStoreMemory());

  /// A client for the store the person chose (or the built-in one).
  static Future<ExtensionStoreClient> forSettings() async {
    final s = await StoreSource.load();
    return ExtensionStoreClient(base: s.uri, publicKeys: s.keys);
  }

  /// Whether there is a store to talk to.
  bool get configured => base.scheme == 'https' && base.host.isNotEmpty;

  String get _store => base.host;

  Uri _url(String path, [Map<String, String>? query]) => base.replace(path: path, queryParameters: query == null || query.isEmpty ? null : query, fragment: '');

  /// One page of what matches [query] (searched by the store in its name, summary, author, id and tags) and [category].
  Future<StorePage> page({String query = '', String? category, int offset = 0, int limit = pageSize}) async {
    if (!configured) throw const StoreException('No extension store is set up.');
    final q = query.trim();
    final bytes = await fetch(
      _url('/v1/extensions', {'limit': '$limit', 'offset': '$offset', if (q.isNotEmpty) 'q': q.length > 60 ? q.substring(0, 60) : q, if (category != null && category.isNotEmpty) 'category': category}),
      maxPageBytes,
    );
    final Object? doc;
    try {
      doc = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const StoreException('The store sent an answer that cannot be read.');
    }
    if (doc is! Map || doc['format'] != 2) throw const StoreException('This app is too old for this store (or the store is too new).');
    final head = doc['head'], headSig = doc['headSig'];
    final trust = await memory.trust(_store);
    final signer = head is String && headSig is String ? await _signer(headDomain, head, headSig, [...publicKeys, ...trust.keys]) : null;
    if (head is! String || signer == null) {
      throw const StoreException('The store\'s catalogue is not signed by the key this app trusts. Nothing was used.');
    }
    final Object? h;
    try {
      h = jsonDecode(head);
    } catch (_) {
      throw const StoreException('The store sent an answer that cannot be read.');
    }
    if (h is! Map || h['format'] != 2) throw const StoreException('This app is too old for this store (or the store is too new).');
    final sequence = h['sequence'], count = h['count'];
    if (sequence is! int || sequence < 1 || count is! int || count < 0) throw const StoreException('The store sent a bad catalogue number.');
    // the head is the signed list of what exists: every id with the SHA-256 of its signed text. An entry that is not listed (one the
    // maintainer removed) or whose text is not the listed one (an older genuine version) is refused, however well it is signed.
    final listed = h['entries'];
    if (listed is! Map || listed.length != count || listed.values.any((v) => v is! String)) throw const StoreException('The store sent a bad catalogue number.');
    // once a head signed by a handed-over key has been seen, the keys built into the app no longer count for later heads
    final signedByBuiltIn = publicKeys.contains(signer);
    if (signedByBuiltIn && trust.retireBaseAfter != null && sequence > trust.retireBaseAfter!) {
      throw const StoreException('The store\'s catalogue is signed with a key that has been replaced. Nothing was used.');
    }
    var newTrust = trust;
    if (!signedByBuiltIn && trust.retireBaseAfter == null) newTrust = StoreTrust(trust.keys, sequence);
    final next = h['nextKey'];
    if (next is Map && next['key'] is String && next['sig'] is String) {
      final nk = (next['key'] as String).trim();
      if (!newTrust.keys.contains(nk) && !publicKeys.contains(nk) && await _keyOk(nk) && await _signer(nextKeyDomain, nk, next['sig'] as String, [signer]) != null) {
        final all = [...newTrust.keys, nk];
        newTrust = StoreTrust(all.length > maxExtraKeys ? all.sublist(all.length - maxExtraKeys) : all, newTrust.retireBaseAfter);
      }
    }
    final revoked = <StoreRevocation>[];
    final rawRevoked = h['revoked'];
    if (rawRevoked != null) {
      if (rawRevoked is! List || rawRevoked.length > 500) throw const StoreException('The store sent a bad "{key}".', {'key': 'revoked'});
      for (final r in rawRevoked) {
        final x = StoreRevocation.tryParse(r);
        if (x == null) throw const StoreException('The store sent a bad "{key}".', {'key': 'revoked'});
        revoked.add(x);
      }
    }
    if (sequence < await memory.lastSequence(_store)) {
      throw const StoreException('The store sent an older catalogue than one this app has seen: it was refused.');
    }
    final total = doc['total'], list = doc['extensions'];
    if (total is! int || total < 0 || total > count || list is! List || list.length > limit || list.length > 50) throw const StoreException('The store sent a bad list.');
    final entries = <StoreEntry>[];
    final sequences = <String, int>{};
    for (final x in list) {
      if (x is! Map || x['doc'] is! String || x['sig'] is! String || await _signer(entryDomain, x['doc'] as String, x['sig'] as String, [...publicKeys, ...newTrust.keys]) == null) {
        throw const StoreException('The store\'s catalogue is not signed by the key this app trusts. Nothing was used.');
      }
      final Object? d;
      try {
        d = jsonDecode(x['doc'] as String);
      } catch (_) {
        throw const StoreException('The store sent an answer that cannot be read.');
      }
      final e = StoreEntry.fromJson(d);
      if (listed[e.id] != _sha(utf8.encode(x['doc'] as String))) throw const StoreException('The store sent an entry that its signed catalogue does not list. Nothing was used.');
      final n = (d as Map)['sequence'];
      if (n is! int || n < 1 || n > sequence) throw const StoreException('The store sent a bad catalogue number.');
      // a genuine entry from before the one this app already knows would bring back an old version
      if (n < await memory.lastSequence('$_store/${e.id}')) throw const StoreException('The store sent an older catalogue than one this app has seen: it was refused.');
      sequences[e.id] = n;
      entries.add(e);
    }
    if (entries.map((e) => e.id).toSet().length != entries.length) throw const StoreException('The store lists an extension twice.');
    await memory.remember(_store, sequence);
    if (newTrust != trust) await memory.rememberTrust(_store, newTrust);
    for (final e in sequences.entries) {
      await memory.remember('$_store/${e.key}', e.value);
    }
    final categories = <String, int>{};
    final cats = doc['categories'];
    if (cats is List) {
      for (final c in cats.take(50)) {
        if (c is Map && c['name'] is String && (c['name'] as String).length <= 20 && c['count'] is int) categories[c['name'] as String] = c['count'] as int;
      }
    }
    return StorePage(sequence, total, entries, categories, revoked);
  }

  static Future<bool> _keyOk(String k) async {
    try {
      return base64.decode(k).length == 32;
    } catch (_) {
      return false;
    }
  }

  /// The one of [keys] (base64 of 32 bytes) that made [signature] (base64 of 64 bytes) of [text] (with [domain] in front); null if none did.
  Future<String?> _signer(String domain, String text, String signature, List<String> keys) async {
    final List<int> sig;
    try {
      sig = base64.decode(signature.trim());
    } catch (_) {
      return null;
    }
    if (sig.length != 64) return null;
    final message = [...utf8.encode(domain), ...utf8.encode(text)];
    for (final k in keys) {
      try {
        final key = base64.decode(k);
        if (key.length != 32) continue;
        if (await Ed25519().verify(message, signature: Signature(sig, publicKey: SimplePublicKey(key, type: KeyPairType.ed25519)))) return k;
      } catch (_) {}
    }
    return null;
  }

  /// The logo (a PNG, its hash as the catalogue says); null if it is wrong in any way (a missing logo is no reason to stop).
  Future<Uint8List?> logo(StoreEntry e) async {
    try {
      final bytes = await fetch(_url('/v1/extensions/${e.id}/logo.png'), StoreEntry.maxLogoBytes);
      if (_sha(bytes) != e.logoSha256) return null;
      if (bytes.length < 8 || bytes[0] != 0x89 || bytes[1] != 0x50 || bytes[2] != 0x4E || bytes[3] != 0x47) return null;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// The zip, exactly the bytes the catalogue promised (size and SHA-256).
  Future<Uint8List> zip(StoreEntry e) async {
    final bytes = await fetch(_url('/v1/extensions/${e.id}/extension.zip'), e.size);
    if (bytes.length != e.size || _sha(bytes) != e.sha256) {
      throw const StoreException('The download is not what the store listed (damaged, or the store changed while you looked). Nothing was installed. Try again.');
    }
    return bytes;
  }

  /// Whether the manifest, the script and the other files (modules, templates) a package was unpacked into are the very files [e] says
  /// the store reviewed: the same set of files, each with the listed hash. A module the store did not list is code nobody reviewed.
  static bool matchesReview(StoreEntry e, String manifestText, String script, Map<String, String> files) {
    if (_sha(utf8.encode(manifestText)) != e.manifestSha256 || _sha(utf8.encode(script)) != e.mainSha256) return false;
    if (files.length != e.filesSha256.length) return false;
    for (final f in files.entries) {
      if (e.filesSha256[f.key] != _sha(utf8.encode(f.value))) return false;
    }
    return true;
  }

  static String _sha(List<int> bytes) => crypto.sha256.convert(bytes).toString();
}
