import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/features/feature.dart';
import 'package:notes/features/toolbar_profiles.dart';

class Store {
  final values = <String, String>{};
  Future<String?> read(String key) async => values[key];
  Future<void> write(String key, String value) async => values[key] = value;
}

Set<String> _allOld() => {for (final f in Feature.values) f.name, 'straighten', 'alignLines', 'mathInk', 'dictate', 'readAloud', 'flipbook'};

Future<(FeatureSettings, Store)> _load(Set<String> on, {Set<String>? known}) async {
  final store = Store();
  store.values[FeatureSettings.enabledKey] = jsonEncode(on.toList());
  store.values[FeatureSettings.knownKey] = jsonEncode((known ?? _allOld()).toList());
  final f = FeatureSettings(store.read, store.write);
  await f.load();
  return (f, store);
}

Set<String> _everythingBut(Iterable<String> off) => _allOld()..removeAll(off);

void main() {
  const merged = {'straighten': Feature.shapes, 'alignLines': Feature.arrange, 'mathInk': Feature.checkMaths, 'dictate': Feature.audio, 'readAloud': Feature.audio, 'flipbook': Feature.present};

  test('the old ids name the tool they went into', () {
    for (final e in merged.entries) {
      expect(Feature.byId(e.key), e.value, reason: e.key);
      expect(Feature.values.where((f) => f.name == e.key), isEmpty);
    }
  });

  for (final e in merged.entries) {
    test('a list with only ${e.key} on of its tool has ${e.value.name} on', () async {
      // everything off but the one old part
      final (f, _) = await _load({e.key});
      expect(f.enabled, {e.value});
    });

    test('a list with ${e.key} off but its tool on keeps ${e.value.name} on, and with all parts off it is off', () async {
      final (f, _) = await _load(_everythingBut([e.key]));
      expect(f.on(e.value), isTrue);
      final parts = [e.value.name, ...merged.entries.where((m) => m.value == e.value).map((m) => m.key)];
      final (g, _) = await _load(_everythingBut(parts));
      expect(g.on(e.value), isFalse);
      expect(g.enabled.length, Feature.values.length - 1);
    });
  }

  test('sound is on when only dictation or only reading aloud was', () async {
    expect((await _load({'dictate'})).$1.on(Feature.audio), isTrue);
    expect((await _load({'readAloud'})).$1.on(Feature.audio), isTrue);
    expect((await _load({'tables'})).$1.on(Feature.audio), isFalse);
  });

  test('a mixed list loads into the merged set', () async {
    final (f, _) = await _load({'tables', 'mathInk', 'flipbook', 'dictate', 'alignLines', 'pdf'});
    expect(f.enabled, {Feature.tables, Feature.checkMaths, Feature.present, Feature.audio, Feature.arrange, Feature.pdf});
  });

  test('the saved list no longer holds the removed ids, and loading it again changes nothing', () async {
    final (f, store) = await _load({'tables', 'mathInk', 'flipbook', 'readAloud', 'shapes', 'straighten'});
    final saved = jsonDecode(store.values[FeatureSettings.enabledKey]!) as List;
    final known = jsonDecode(store.values[FeatureSettings.knownKey]!) as List;
    for (final id in merged.keys) {
      expect(saved, isNot(contains(id)));
      expect(known, isNot(contains(id)));
    }
    expect(saved, containsAll(['tables', 'checkMaths', 'present', 'audio', 'shapes']));
    final again = FeatureSettings(store.read, store.write);
    await again.load();
    expect(again.enabled, f.enabled);
    // (a switch afterwards writes no removed ids either)
    await again.set(Feature.tables, false);
    expect(store.values[FeatureSettings.enabledKey]!, isNot(contains('straighten')));
    expect(store.values[FeatureSettings.knownKey]!, isNot(contains('flipbook')));
  });

  test('shapes on and straight lines off keeps straightening off, once', () async {
    final (f, store) = await _load(_everythingBut(['straighten']));
    expect(f.on(Feature.shapes), isTrue);
    expect(store.values[FeatureSettings.straightenSetting], '0');
    // the person turns it on again in the drawing bar: a later start does not undo that
    store.values[FeatureSettings.straightenSetting] = '1';
    final again = FeatureSettings(store.read, store.write);
    await again.load();
    expect(store.values[FeatureSettings.straightenSetting], '1');
  });

  test('shapes and straight lines both on leave the straightening setting alone', () async {
    final (_, store) = await _load(_allOld());
    expect(store.values.containsKey(FeatureSettings.straightenSetting), isFalse);
    final (_, store2) = await _load({'tables'});
    expect(store2.values.containsKey(FeatureSettings.straightenSetting), isFalse);
  });

  test('a list from before the known record loads too', () async {
    final store = Store();
    store.values[FeatureSettings.enabledKey] = jsonEncode(['shapes', 'mathInk']);
    final f = FeatureSettings(store.read, store.write);
    await f.load();
    expect(f.on(Feature.checkMaths), isTrue);
    expect(f.on(Feature.shapes), isTrue);
    expect(store.values[FeatureSettings.straightenSetting], '0');
  });

  test('the uses name only existing tools, and a toolbar profile with old ids loads into the merged tools', () {
    for (final a in UseArea.values) {
      expect(a.features.every(Feature.values.contains), isTrue);
    }
    expect(UseArea.maths.features, contains(Feature.checkMaths));
    expect(UseArea.everyday.features, contains(Feature.audio));
    final p = ToolbarProfile.fromJson({
      'id': 'a',
      'name': 'Old',
      'top': <String>[],
      'bottom': <String>[],
      'hidden': <String>[],
      'tools': ['mathInk', 'flipbook', 'tables'],
      'known': [..._allOld()],
    })!;
    expect(p.tools, {Feature.checkMaths, Feature.present, Feature.tables});
    expect(jsonEncode(p.toJson()), isNot(contains('flipbook')));
  });
}
