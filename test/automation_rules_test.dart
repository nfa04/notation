import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notes/automations/automation.dart';
import 'package:notes/automations/automation_service.dart';
import 'package:notes/data/app_database.dart';
import 'package:notes/data/automation_rules.dart';
import 'package:notes/data/task_repository.dart';

import 'devicesync/harness.dart';
import 'support/temp_dir.dart';

/// Automation rules, one setting each, between devices that have them so and devices that only know the one list.
Automation rule(String id, {String title = 'x', bool enabled = true, AutomationAction action = AutomationAction.addTask}) =>
    Automation(id: id, event: AutomationEvent.appStarted, action: action, params: {'title': title}, enabled: enabled);

Future<void> later() => Future<void>.delayed(const Duration(milliseconds: 3));

extension on Device {
  AutomationRules get rules => AutomationRules(settings);

  Future<void> add(Automation a) async {
    await later();
    await rules.put(a.id, a.toJson(status: false));
    await rules.publish();
  }

  Future<void> remove(String id) async {
    await later();
    await rules.delete(id);
    await rules.publish();
  }

  /// `id` -> title and whether it is on.
  Future<Map<String, String>> have() async => {
        for (final e in (await rules.all()).entries)
          for (final a in Automation.decodeAll('[${e.value}]')) a.id: '${a.params['title']}${a.enabled ? '' : ' (off)'}',
      };

  // ---- as a version that only knows the list does it

  Future<List<Automation>> list() async => Automation.decodeAll(await settings.get('automations'));

  Future<void> writeList(List<Automation> all) async {
    await later();
    await settings.set('automations', Automation.encodeAll(all, status: false));
  }
}

/// A meeting of two devices of this version: what each gives is read before either takes.
Future<void> meet(Device a, Device b) async {
  final ma = await a.library.manifest(), mb = await b.library.manifest();
  final pa = await a.library.plan(b.identity.id, a.identity.id, mb);
  final pb = await b.library.plan(a.identity.id, b.identity.id, ma);
  bool ours(String k) => k.startsWith('automation');
  final toA = [for (final k in pa.settings.where(ours)) await b.library.settingValue(k)];
  final toB = [for (final k in pb.settings.where(ours)) await a.library.settingValue(k)];
  for (final s in toA) {
    await a.library.applySetting(s!);
  }
  for (final s in toB) {
    await b.library.applySetting(s!);
  }
}

/// A meeting with a device of an older version: it takes the list of the other when that one is later, and knows nothing else.
Future<void> meetOld(Device now, Device old) async {
  final theirs = await old.library.settingValue('automations');
  final mine = await now.library.settingValue('automations');
  final wanted = theirs != null && (await now.library.plan(old.identity.id, now.identity.id, await old.library.manifest())).settings.contains('automations');
  if (mine != null && (theirs == null || mine.hlc > theirs.hlc)) await old.settings.setFromSync('automations', mine.value, mine.at, hlc: mine.hlc);
  if (wanted) await now.library.applySetting(theirs);
}

void main() {
  setUpAll(AppDatabase.initFfi);

  late Directory root;
  late Device a, b, old;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('rules_');
    a = await Device.create('Laptop', root);
    b = await Device.create('Tablet', root);
    old = await Device.create('Phone', root);
  });
  tearDown(() async {
    for (final d in [a, b, old]) {
      await d.db.close();
    }
    await deleteTree(root);
  });

  test('rules added on two devices at once are both kept', () async {
    await a.add(rule('1'));
    await b.add(rule('2'));
    await meet(a, b);
    await meet(a, b);
    expect((await a.have()).keys, ['1', '2']);
    expect((await b.have()).keys, ['1', '2']);
    expect(await a.settings.get('automations'), await b.settings.get('automations'));
  });

  test('of an edit and a deletion of one rule the later counts, on both', () async {
    await a.add(rule('1'));
    await a.add(rule('2'));
    await meet(a, b);
    await a.add(rule('1', title: 'edited'));
    await b.remove('1');
    await b.remove('2');
    await a.add(rule('2', title: 'edited'));
    await meet(a, b);
    await meet(a, b);
    expect(await a.have(), {'2': 'edited'});
    expect(await b.have(), {'2': 'edited'});
  });

  test('the rules of one list are taken over once, also by two devices at different times', () async {
    await a.writeList([rule('1'), rule('2')]);
    await b.settings.setFromSync('automations', (await a.settings.get('automations'))!, DateTime.now().millisecondsSinceEpoch);
    await a.rules.takeStored();
    final once = (await a.settings.allWhere((k) => k.startsWith('automation')));
    await a.rules.takeStored();
    expect(await a.settings.allWhere((k) => k.startsWith('automation')), once);
    await a.add(rule('3'));
    await b.rules.takeStored();
    await meet(a, b);
    await meet(a, b);
    expect((await a.have()).keys, ['1', '2', '3']);
    expect((await b.have()).keys, ['1', '2', '3']);
  });

  test('what an older version adds, changes and deletes is taken over, and it gets what is made here', () async {
    await a.add(rule('1'));
    await a.add(rule('2'));
    await a.add(rule('4'));
    await meetOld(a, old);
    expect((await old.list()).map((r) => r.id), ['1', '2', '4']);
    // adds one, switches one off (which keeps its params), deletes one
    await old.writeList([for (final r in await old.list()) if (r.id != '1') r.copyWith(enabled: false), rule('3')]);
    await meetOld(a, old);
    await meetOld(a, old); // (the older version takes the list at the meeting after the one that read its own)
    expect(await a.have(), {'2': 'x (off)', '3': 'x', '4': 'x (off)'});
    expect((await old.list()).map((r) => r.id), ['2', '3', '4']);
    // edits one in its dialog, which makes the params anew
    await old.writeList([for (final r in await old.list()) r.id == '2' ? rule('2', title: 'from the phone') : r]);
    await meetOld(a, old);
    await meetOld(a, old);
    expect(await a.have(), {'2': 'from the phone', '3': 'x', '4': 'x (off)'});
    // and nothing moves once both have the same
    final settled = await a.settings.allWhere((k) => k.startsWith('automation'));
    await meetOld(a, old);
    expect(await a.settings.allWhere((k) => k.startsWith('automation')), settled);
  });

  test('a rule deleted here does not stay back because an older version still listed it', () async {
    await a.add(rule('1'));
    await a.add(rule('2'));
    await meetOld(a, old);
    await a.remove('1');
    await old.writeList([...await old.list(), rule('3')]); // (without having heard of the deletion)
    await meetOld(b, old); // (a new device hears of the rules from the older one first)
    expect((await b.have()).keys, ['1', '2', '3']);
    await meet(a, b);
    await meet(a, b);
    expect((await a.have()).keys, ['2', '3']);
    expect((await b.have()).keys, ['2', '3']);
  });

  test('a list of an older version that does not know of a rule does not delete it', () async {
    await a.writeList([rule('1')]);
    await old.settings.setFromSync('automations', (await a.settings.get('automations'))!, DateTime.now().millisecondsSinceEpoch);
    await a.rules.takeStored();
    await a.add(rule('2'));
    await old.writeList([...await old.list(), rule('3')]); // (written later, without having seen rule 2)
    await meetOld(a, old);
    await meetOld(a, old);
    expect((await a.have()).keys, ['1', '2', '3']);
    expect((await old.list()).map((r) => r.id), ['1', '2', '3']);
  });

  test('a rule changed here is not deleted by an older version that had not seen the change', () async {
    await a.add(rule('1'));
    await a.add(rule('2'));
    await meetOld(a, old);
    await a.add(rule('1', title: 'changed here'));
    await old.writeList([for (final r in await old.list()) if (r.id != '1') r]);
    await meetOld(a, old);
    await meetOld(a, old);
    expect(await a.have(), {'1': 'changed here', '2': 'x'});
    expect((await old.list()).map((r) => r.id), ['1', '2']);
  });

  test('of two differing rules from a list that says nothing of itself both are kept, the other switched off', () async {
    await a.add(rule('1', title: 'here'));
    await old.writeList([rule('1', title: 'there')]);
    await meetOld(a, old);
    final have = await a.have();
    expect(have['1'], 'there');
    expect(have.values, contains('here (off)'));
    expect(have.length, 2);
    await meetOld(a, old);
    expect(await a.have(), have);
  });

  test('a rule with an action an older version does not know is not taken as deleted there', () async {
    await a.add(rule('1'));
    await a.rules.put('2', {'id': '2', 'event': 'appStarted', 'action': 'somethingNew', 'params': const <String, String>{}});
    await a.rules.publish();
    await meetOld(a, old);
    await old.writeList(await old.list()..add(rule('3'))); // (what it cannot read is not in what it writes)
    await meetOld(a, old);
    expect((await a.rules.all()).keys, ['1', '2', '3']);
  });

  test('the service writes only the rule that changed', () async {
    final service = AutomationService(a.repo, TaskRepository(a.db), settings: a.settings);
    await service.load();
    await service.add(rule('1'));
    // another device's rule arrives, and this one has not read it yet
    await a.settings.set('automation:2', AutomationRules.canonical(rule('2').toJson(status: false)));
    await service.update(rule('1', title: 'y'));
    expect(await a.have(), {'1': 'y', '2': 'x'});
    await service.remove('1');
    expect(await a.have(), {'2': 'x'});
    expect(await a.settings.get('automation:1'), '');
    service.dispose();
  });
}
