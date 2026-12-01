import 'package:flutter_test/flutter_test.dart';
import 'package:notes/extensions/extension_doors.dart';
import 'package:notes/extensions/extension_manifest.dart' show ManifestException;

/// The checks of every "door" of a manifest, one by one with the lists as a manifest writes them (doors_test reaches them through a whole
/// manifest): what is let through, what is refused, and what is just too much.
Matcher refusedWith(Pattern message) => throwsA(isA<ManifestException>().having((e) => e.message, 'message', contains(message)));

void main() {
  group('the shape of every list', () {
    test('nothing given is an empty list, for every door', () {
      expect(ExtensionImporter.parse(null), isEmpty);
      expect(ExtensionExporter.parse(null), isEmpty);
      expect(ExtensionCommand.parse(null), isEmpty);
      expect(ExtensionField.parse(null, 'settings'), isEmpty);
      expect(ExtensionBlock.parse(null), isEmpty);
      expect(ExtensionAgentTool.parse(null), isEmpty);
      expect(ExtensionCapture.parse(null), isEmpty);
      expect(ExtensionTemplate.parse(null), isEmpty);
      expect(parseReactions(null), isEmpty);
      expect(parseModules(null, 'main.js'), isEmpty);
    });

    test('something that is not a list of objects is refused', () {
      expect(() => ExtensionExporter.parse('tex'), refusedWith('list'));
      expect(() => ExtensionExporter.parse({'id': 'a'}), refusedWith('list'));
      expect(() => ExtensionExporter.parse([1, 2]), refusedWith('list'));
      expect(() => ExtensionExporter.parse(['a']), refusedWith('list'));
    });

    test('too many entries are refused, exactly at the limit is fine', () {
      List<Map<String, Object?>> exporters(int n) => [for (var i = 0; i < n; i++) {'id': 'e$i', 'title': 'E$i', 'extension': 'tex'}];
      expect(ExtensionExporter.parse(exporters(20)), hasLength(20));
      expect(() => ExtensionExporter.parse(exporters(21)), refusedWith('at most 20'));
    });

    test('an id is a-z, digits, dash and underscore, up to 40 letters; a title is up to 60, not empty', () {
      Map<String, Object?> e(Object? id, Object? title) => {'id': id, 'title': title, 'extension': 'tex'};
      expect(ExtensionExporter.parse([e('a', 'A')]).single.id, 'a');
      expect(ExtensionExporter.parse([e('a' * 40, 'A')]), hasLength(1));
      for (final id in ['', 'A', 'a b', 'a.b', 'a' * 41, null, 5, '../x', 'é']) {
        expect(() => ExtensionExporter.parse([e(id, 'T')]), refusedWith('valid "id"'), reason: '$id');
      }
      for (final title in ['', '   ', null, 't' * 61, 7]) {
        expect(() => ExtensionExporter.parse([e('ok', title)]), refusedWith('title'), reason: '$title');
      }
      expect(ExtensionExporter.parse([e('ok', '  Spaces  ')]).single.title, 'Spaces');
      expect(ExtensionExporter.parse([e('ok', 't' * 60)]), hasLength(1));
    });
  });

  group('importers', () {
    Map<String, Object?> imp(Object? accepts, [Object? description]) => {'id': 'i', 'title': 'I', 'accepts': accepts, 'description': ?description};

    test('file endings, folders, zips and accounts are accepted, and give what the picker shows', () {
      final i = ExtensionImporter.parse([imp(['.ENEX'.toLowerCase(), 'zip', 'folder'])]).single;
      expect(i.extensions, ['enex', 'zip']);
      expect(i.fromFolder, isTrue);
      expect(i.fromAccount, isFalse);
      expect(ExtensionImporter.parse([imp(['account'])]).single.fromAccount, isTrue);
    });

    test('nothing to accept, an unknown kind or an account mixed with files is refused', () {
      expect(() => ExtensionImporter.parse([imp(null)]), refusedWith('needs "accepts"'));
      expect(() => ExtensionImporter.parse([imp([])]), refusedWith('needs "accepts"'));
      expect(() => ExtensionImporter.parse([imp(['enex'])]), refusedWith('accepts'));
      expect(() => ExtensionImporter.parse([imp(['.toolongending'])]), refusedWith('accepts'));
      expect(() => ExtensionImporter.parse([imp(['.ENEX'])]), refusedWith('accepts'), reason: 'endings are written in lower case');
      expect(() => ExtensionImporter.parse([imp(['account', '.enex'])]), refusedWith('cannot be mixed'));
      expect(() => ExtensionImporter.parse([imp('zip')]), refusedWith('accepts'));
    });

    test('a description is optional, short and text', () {
      expect(ExtensionImporter.parse([imp(['zip'], 'Reads it')]).single.description, 'Reads it');
      expect(() => ExtensionImporter.parse([imp(['zip'], 'd' * 201)]), refusedWith('description'));
      expect(() => ExtensionImporter.parse([imp(['zip'], 5)]), refusedWith('description'));
    });

    test('what is written out is what is read back', () {
      final i = ExtensionImporter.parse([imp(['.csv', 'zip'], 'Tables')]).single;
      final again = ExtensionImporter.parse([i.toJson()]).single;
      expect(again.toJson(), i.toJson());
    });
  });

  group('exporters, commands, blocks', () {
    test('an exporter\'s ending has no dot and is lower case', () {
      for (final ext in ['.tex', 'TEX', '', 'toolongend', null, 3, 'a b']) {
        expect(() => ExtensionExporter.parse([{'id': 'x', 'title': 'X', 'extension': ext}]), refusedWith('"extension"'), reason: '$ext');
      }
    });

    test('a command is in the palette and the note menu unless it says where', () {
      expect(ExtensionCommand.parse([{'id': 'c', 'title': 'C'}]).single.where, [CommandPlace.palette, CommandPlace.noteMenu]);
      expect(ExtensionCommand.parse([{'id': 'c', 'title': 'C', 'where': <String>[]}]).single.where, [CommandPlace.palette, CommandPlace.noteMenu]);
      expect(ExtensionCommand.parse([{'id': 'c', 'title': 'C', 'where': ['dashboard', 'dashboard']}]).single.where, [CommandPlace.dashboard], reason: 'a place named twice is one place');
      expect(() => ExtensionCommand.parse([{'id': 'c', 'title': 'C', 'where': ['sidebar']}]), refusedWith('sidebar'));
      expect(() => ExtensionCommand.parse([{'id': 'c', 'title': 'C', 'where': 'palette'}]), refusedWith('where'));
      expect(() => ExtensionCommand.parse([{'id': 'c', 'title': 'C', 'where': ['palette', 'noteMenu', 'dashboard', 'palette']}]), refusedWith('where'));
    });

    test('a block names a lower case language', () {
      expect(ExtensionBlock.parse([{'id': 'b', 'title': 'B', 'language': 'c++'}]).single.language, 'c++');
      for (final lang in ['', 'Chess', '+x', 'a' * 21, null, 4]) {
        expect(() => ExtensionBlock.parse([{'id': 'b', 'title': 'B', 'language': lang}]), refusedWith('"language"'), reason: '$lang');
      }
    });
  });

  group('fields', () {
    List<ExtensionField> parse(Object? f, {bool secret = true}) => ExtensionField.parse([f], 'settings', allowSecret: secret);

    test('a field is text unless it says what it is', () {
      expect(parse({'id': 'a', 'title': 'A'}).single.type, FieldType.text);
      expect(parse({'id': 'a', 'title': 'A', 'type': 'number', 'default': 3}).single.initial, 3);
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'colour'}), refusedWith('unknown "type"'));
    });

    test('a default has to fit the type', () {
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'number', 'default': '3'}), refusedWith('"default"'));
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'number', 'default': double.infinity}), refusedWith('"default"'));
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'boolean', 'default': 1}), refusedWith('"default"'));
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'secret', 'default': 'x'}), refusedWith('"default"'), reason: 'a secret has no default');
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'text', 'default': 't' * 401}), refusedWith('"default"'));
      expect(parse({'id': 'a', 'title': 'A', 'type': 'boolean', 'default': false}).single.initial, false);
    });

    test('a choice needs choices, as a list or as a map, and its default is one of them', () {
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'choice'}), refusedWith('needs "choices"'));
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'choice', 'choices': []}), refusedWith('needs "choices"'));
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'choice', 'choices': [for (var i = 0; i < 31; i++) 'c$i']}), refusedWith('needs "choices"'));
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'choice', 'choices': ['x', 5]}), refusedWith('needs "choices"'));
      final list = parse({'id': 'a', 'title': 'A', 'type': 'choice', 'choices': ['x', 'y'], 'default': 'y'}).single;
      expect(list.choices, {'x': 'x', 'y': 'y'});
      final map = parse({'id': 'a', 'title': 'A', 'type': 'choice', 'choices': {'k': 'Label'}}).single;
      expect(map.choices, {'k': 'Label'});
      expect(() => parse({'id': 'a', 'title': 'A', 'type': 'choice', 'choices': ['x'], 'default': 'z'}), refusedWith('"default"'));
    });

    test('a secret can be a setting but not a line of a form', () {
      expect(parse({'id': 'k', 'title': 'Key', 'type': 'secret'}).single.type, FieldType.secret);
      expect(() => parse({'id': 'k', 'title': 'Key', 'type': 'secret'}, secret: false), refusedWith('only be a setting'));
    });

    test('a form from a script is read with the id for a title, and its errors are format errors', () {
      final fields = ExtensionField.parseForm([{'id': 'name'}, {'id': 'age', 'title': 'Age', 'type': 'number'}]);
      expect(fields.map((f) => f.title), ['name', 'Age']);
      expect(() => ExtensionField.parseForm([{'id': 'p', 'type': 'secret'}]), throwsFormatException);
      expect(() => ExtensionField.parseForm(['x']), throwsFormatException);
      expect(() => ExtensionField.parseForm([for (var i = 0; i < 13; i++) {'id': 'f$i'}]), throwsFormatException);
    });

    test('what is written out is read back', () {
      final f = parse({'id': 'a', 'title': 'A', 'type': 'choice', 'choices': ['x', 'y'], 'default': 'x'}).single;
      final back = parse(f.toJson()).single;
      expect(back.toJson(), f.toJson());
    });
  });

  group('agent tools', () {
    Map<String, Object?> tool([Object? args, Object? description = 'Does it']) => {'id': 't', 'title': 'T', 'description': description, 'args': ?args};

    test('a tool needs a description for the assistant', () {
      expect(() => ExtensionAgentTool.parse([tool(null, '')]), refusedWith('needs a "description"'));
      expect(() => ExtensionAgentTool.parse([tool(null, null)]), refusedWith('needs a "description"'));
      expect(() => ExtensionAgentTool.parse([tool(null, 'd' * 301)]), refusedWith('description'));
    });

    test('arguments are names with short descriptions, up to eight', () {
      expect(ExtensionAgentTool.parse([tool({'query': 'What to look for'})]).single.args, {'query': 'What to look for'});
      expect(() => ExtensionAgentTool.parse([tool({'1bad': 'x'})]), refusedWith('names are letters'));
      expect(() => ExtensionAgentTool.parse([tool({'with space': 'x'})]), refusedWith('names are letters'));
      expect(() => ExtensionAgentTool.parse([tool({'a': 5})]), refusedWith('names are letters'));
      expect(() => ExtensionAgentTool.parse([tool({'a': 'x' * 201})]), refusedWith('names are letters'));
      expect(() => ExtensionAgentTool.parse([tool({for (var i = 0; i < 9; i++) 'a$i': 'x'})]), refusedWith('up to 8'));
      expect(() => ExtensionAgentTool.parse([tool(['a'])]), refusedWith('up to 8'));
      expect(ExtensionAgentTool.parse([tool({for (var i = 0; i < 8; i++) 'a$i': 'x'})]).single.args, hasLength(8));
    });

    test('at most ten tools', () {
      List<Map<String, Object?>> many(int n) => [for (var i = 0; i < n; i++) {...tool(), 'id': 't$i'}];
      expect(ExtensionAgentTool.parse(many(10)), hasLength(10));
      expect(() => ExtensionAgentTool.parse(many(11)), refusedWith('at most 10'));
    });
  });

  group('capture handlers', () {
    Map<String, Object?> cap(Object? sites) => {'id': 'c', 'title': 'C', 'sites': sites};

    test('sites are domain names; a handler matches the site and its sub-domains, not look-alikes', () {
      final c = ExtensionCapture.parse([cap(['arxiv.org', 'docs.example.co.uk'])]).single;
      expect(c.matches('arxiv.org'), isTrue);
      expect(c.matches('export.ARXIV.org'), isTrue);
      expect(c.matches('notarxiv.org'), isFalse);
      expect(c.matches('arxiv.org.evil.example'), isFalse);
      expect(c.matches(''), isFalse);
      expect(c.matches('org'), isFalse);
    });

    test('anything that is not a bare domain name is refused', () {
      for (final bad in ['https://arxiv.org', 'arxiv', 'arxiv.org/path', '-a.org', 'a..org', 'a b.org', 'ARXIV.ORG', '*.org', 'a.org:80']) {
        expect(() => ExtensionCapture.parse([cap([bad])]), refusedWith('sites'), reason: bad);
      }
      expect(() => ExtensionCapture.parse([cap(null)]), refusedWith('needs "sites"'));
      expect(() => ExtensionCapture.parse([cap([])]), refusedWith('needs "sites"'));
    });
  });

  group('templates, reactions and modules', () {
    test('a template file is a .md file inside the package', () {
      expect(ExtensionTemplate.parse([{'id': 't', 'title': 'T', 'file': 'templates/a.md'}]).single.file, 'templates/a.md');
      for (final bad in ['../a.md', 'a/../b.md', '/etc/x.md', 'a//b.md', 'a.txt', 'a.md.js', '', null, 'x' * 90 + '.md', '.hidden.md']) {
        expect(() => ExtensionTemplate.parse([{'id': 't', 'title': 'T', 'file': bad}]), refusedWith('needs a "file"'), reason: '$bad');
      }
    });

    test('a reaction names an event that exists and an action id', () {
      expect(parseReactions({'noteClosed': 'tidy'}), {'noteClosed': 'tidy'});
      expect(() => parseReactions({'noteExploded': 'tidy'}), refusedWith('not an event'));
      expect(() => parseReactions({'noteClosed': 'Tidy Up'}), refusedWith('id of one of its actions'));
      expect(() => parseReactions({'noteClosed': 5}), refusedWith('id of one of its actions'));
      expect(() => parseReactions(['noteClosed']), refusedWith('"on"'));
      final tooMany = {for (final e in reactableEvents) e: 'a', 'extra1': 'a', 'extra2': 'a', 'extra3': 'a', 'extra4': 'a'};
      expect(() => parseReactions(tooMany), refusedWith('"on"'));
    });

    test('modules are .js files inside the package, not the main one, not twice', () {
      expect(parseModules(['lib/a.js', 'b.js'], 'main.js'), ['lib/a.js', 'b.js']);
      expect(() => parseModules(['main.js'], 'main.js'), refusedWith('modules'));
      expect(() => parseModules(['a.js', 'a.js'], 'main.js'), refusedWith('twice'));
      expect(() => parseModules(['../a.js'], 'main.js'), refusedWith('modules'));
      expect(() => parseModules(['a.txt'], 'main.js'), refusedWith('modules'));
      expect(() => parseModules('a.js', 'main.js'), refusedWith('modules'));
      expect(() => parseModules([for (var i = 0; i < 11; i++) 'm$i.js'], 'main.js'), refusedWith('modules'));
      expect(parseModules([for (var i = 0; i < 10; i++) 'm$i.js'], 'main.js'), hasLength(10));
    });
  });
}
