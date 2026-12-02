import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/lookup_panel.dart';
import 'package:notes/screens/panel_controller.dart';

void main() {
  test('one panel at a time; toggling a second one shuts the first', () {
    final p = PanelController();
    var notified = 0;
    p.addListener(() => notified++);
    p.toggle(SidePanel.outline);
    expect(p.outlineOpen, isTrue);
    p.toggle(SidePanel.history);
    expect(p.outlineOpen, isFalse);
    expect(p.historyOpen, isTrue);
    p.toggle(SidePanel.history);
    expect(p.anyOpen, isFalse);
    expect(notified, 3);
    p.closeAll();
    expect(notified, 3, reason: 'nothing was open: nothing changed');
  });

  test('close shuts only the panel that is open', () {
    final p = PanelController()..show(SidePanel.layers);
    p.close(SidePanel.audio);
    expect(p.layersOpen, isTrue);
    p.close(SidePanel.layers);
    expect(p.anyOpen, isFalse);
  });

  test('the look-up is a panel too, and leaves with it', () {
    final p = PanelController();
    p.showLookup((term: 'entropy', source: LookupSource.values.first, address: null));
    expect(p.open, SidePanel.lookup);
    expect(p.lookup!.term, 'entropy');
    p.showLookup((term: 'enthalpy', source: LookupSource.values.first, address: null));
    expect(p.lookup!.term, 'enthalpy');
    p.show(SidePanel.outline);
    expect(p.lookup, isNull);
  });

  test('the width clamps between 280 and 70 % of the screen, and moving it changes no panel', () {
    final p = PanelController();
    expect(p.widthOn(1600), 420);
    final look = p.look;
    var notified = 0;
    p.addListener(() => notified++);
    p.drag(-100, 1600);
    expect(p.widthOn(1600), 520);
    p.drag(-5000, 1600);
    expect(p.widthOn(1600), 1120);
    p.drag(5000, 1600);
    expect(p.widthOn(1600), 280);
    expect(notified, 3);
    expect(p.look, look, reason: 'the editor is not built for a width');
    // a narrower screen caps what was set on a wide one
    p.drag(-5000, 1600);
    expect(p.widthOn(1000), 700);
  });

  test('a screen has room for a panel from 900 wide; narrower ones use a sheet or a page', () {
    expect(PanelController.hasRoom(899), isFalse);
    expect(PanelController.hasRoom(900), isTrue);
  });

  test('the search switch is its own and is seen by the editor', () {
    final p = PanelController();
    final look = p.look;
    p.findOpen = true;
    expect(p.look, isNot(look));
    p.findOpen = false;
    expect(p.look, look);
  });
}
