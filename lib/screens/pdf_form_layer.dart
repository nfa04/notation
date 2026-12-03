import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LengthLimitingTextInputFormatter;
import 'package:pdf_overlay/pdf_overlay.dart' show PdfFormKind;

import '../l10n/language.dart';
import '../pdf/pdf_forms.dart';
import 'pdf_forms_controller.dart';

/// The form fields of one imported PDF page, over its picture. What was filled into a field is drawn over the field as the PDF drew it
/// (so a changed field shows its new value, in every mode); where the hand and not the pen is at work ([interactive]) the fields are
/// marked, and a tap fills them in: a text field is written in where it is, a checkbox or radio button is switched, a choice opens a menu.
/// The editor puts it in the page below the layer the pen writes through, so the pen always writes.
class PdfFormLayer extends StatelessWidget {
  final PdfFormsController controller;
  final int pageIndex;
  final double width;
  final double height;

  /// Whether the fields can be filled in now (the mode for selecting; not where the pen writes).
  final bool interactive;

  /// Whether a tap may start filling a field in now (not while a pen is down: the hand resting beside it is no tap).
  final bool Function() canTap;

  const PdfFormLayer({super.key, required this.controller, required this.pageIndex, required this.width, required this.height, required this.interactive, required this.canTap});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PdfPageForms?>(
      valueListenable: controller.of(pageIndex),
      builder: (context, forms, _) {
        if (forms == null || forms.isEmpty) return const SizedBox.shrink();
        final scale = forms.pageWidth > 0 ? width / forms.pageWidth : 1.0;
        return Positioned.fill(
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) => Stack(
              clipBehavior: Clip.none,
              children: [
                for (final f in forms.fields)
                  for (var i = 0; i < f.places.length; i++)
                    if (interactive || controller.changed(f))
                      Positioned(
                        key: ValueKey('form-${f.key}-$i'),
                        left: f.places[i].rect.left * scale,
                        top: f.places[i].rect.top * scale,
                        width: f.places[i].rect.width * scale,
                        height: f.places[i].rect.height * scale,
                        child: _FormBox(controller: controller, field: f, onValue: f.places[i].onValue, scale: scale, interactive: interactive, canTap: canTap),
                      ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _FormBox extends StatefulWidget {
  final PdfFormsController controller;
  final PageField field;
  final String? onValue;
  final double scale;
  final bool interactive;
  final bool Function() canTap;

  const _FormBox({required this.controller, required this.field, required this.onValue, required this.scale, required this.interactive, required this.canTap});

  @override
  State<_FormBox> createState() => _FormBoxState();
}

class _FormBoxState extends State<_FormBox> {
  bool _editing = false;
  final FocusNode _focus = FocusNode();
  final TextEditingController _text = TextEditingController();

  PdfFormsController get _c => widget.controller;
  PageField get _f => widget.field;
  PdfFormKind get _kind => _f.field.kind;
  bool get _readOnly => _f.field.readOnly;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editing) _commit();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _commit() {
    if (!_editing) return;
    _editing = false;
    _c.set(_f, [_text.text]);
    if (mounted) setState(() {});
  }

  void _startEditing() {
    _text.text = _c.valueOf(_f).firstOrNull ?? '';
    _text.selection = TextSelection.collapsed(offset: _text.text.length);
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  Future<void> _chooseFrom(BuildContext context) async {
    final box = context.findRenderObject() as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final at = RelativeRect.fromRect(Rect.fromPoints(box.localToGlobal(Offset.zero, ancestor: overlay), box.localToGlobal(box.size.bottomRight(Offset.zero), ancestor: overlay)), Offset.zero & overlay.size);
    final now = _c.valueOf(_f);
    final multi = _f.field.multiSelect;
    final picked = await showMenu<String>(
      context: context,
      position: at,
      items: [
        for (final o in _f.field.options)
          if (multi)
            CheckedPopupMenuItem<String>(value: o.value, checked: now.contains(o.value), child: Text(o.label))
          else
            PopupMenuItem<String>(value: o.value, child: Text(o.label, style: now.contains(o.value) ? const TextStyle(fontWeight: FontWeight.bold) : null)),
        if (now.isNotEmpty) PopupMenuItem<String>(value: '', child: Text(tr('Clear'))),
      ],
    );
    if (picked == null) return;
    if (picked.isEmpty) {
      _c.set(_f, const []);
    } else if (multi) {
      _c.set(_f, now.contains(picked) ? [for (final v in now) if (v != picked) v] : [...now, picked]);
    } else {
      _c.set(_f, [picked]);
    }
  }

  void _tap(BuildContext context) {
    if (!widget.interactive || _readOnly || !widget.canTap()) return;
    switch (_kind) {
      case PdfFormKind.text:
        if (!_editing) _startEditing();
      case PdfFormKind.checkbox:
        _c.toggle(_f, widget.onValue, radio: false);
      case PdfFormKind.radio:
        _c.toggle(_f, widget.onValue, radio: true);
      case PdfFormKind.choice:
        _chooseFrom(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final changed = _c.changed(_f);
    final value = _c.valueOf(_f);
    final field = _f.field;
    final scale = widget.scale;
    return LayoutBuilder(builder: (context, box) {
      final h = box.maxHeight / scale;
      final size = (field.fontSize > 0 ? field.fontSize : (field.multiline ? 12.0 : (h - 4).clamp(4.0, 12.0))) * scale;
      Widget content;
      switch (_kind) {
        case PdfFormKind.checkbox:
        case PdfFormKind.radio:
          content = _c.isOn(_f, widget.onValue) ? CustomPaint(painter: _MarkPainter(radio: _kind == PdfFormKind.radio), size: Size.infinite) : const SizedBox.expand();
        case PdfFormKind.text:
        case PdfFormKind.choice:
          if (_editing) {
            content = TextField(
              key: ValueKey('form-edit-${_f.key}'),
              controller: _text,
              focusNode: _focus,
              maxLines: field.multiline ? null : 1,
              obscureText: field.password,
              style: TextStyle(fontSize: size, color: Colors.black, height: 1.1),
              inputFormatters: [if (field.maxLength != null) LengthLimitingTextInputFormatter(field.maxLength)],
              keyboardType: field.multiline ? TextInputType.multiline : TextInputType.text,
              decoration: const InputDecoration.collapsed(hintText: null),
              onSubmitted: field.multiline ? null : (_) => _commit(),
              onTapOutside: (_) => _focus.unfocus(),
            );
          } else {
            final text = shownText(value, field);
            final shown = field.password ? '*' * text.length : text;
            content = text.isEmpty
                ? const SizedBox.expand()
                : Align(
                    alignment: field.multiline ? Alignment.topLeft : Alignment.centerLeft,
                    child: field.multiline
                        ? Text(shown, style: TextStyle(fontSize: size, color: Colors.black, height: 1.1))
                        : FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(shown, maxLines: 1, style: TextStyle(fontSize: size, color: Colors.black, height: 1.1))),
                  );
          }
      }
      final decorated = DecoratedBox(
        decoration: BoxDecoration(
          // (a field that was changed covers what the PDF drew in it; one that was not is only marked)
          color: changed || _editing ? Colors.white : (widget.interactive && !_readOnly ? primary.withValues(alpha: 0.08) : null),
          border: changed || _editing ? Border.all(color: Colors.black38, width: 0.8) : (widget.interactive && !_readOnly ? Border.all(color: primary.withValues(alpha: 0.35), width: 0.8) : null),
        ),
        child: Padding(padding: EdgeInsets.symmetric(horizontal: 2 * scale), child: content),
      );
      if (!widget.interactive || _readOnly) return IgnorePointer(child: decorated);
      return MouseRegion(
        cursor: _kind == PdfFormKind.text ? SystemMouseCursors.text : SystemMouseCursors.click,
        child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _tap(context), child: decorated),
      );
    });
  }
}

/// The check of a checkbox, or the dot of a radio button.
class _MarkPainter extends CustomPainter {
  final bool radio;
  _MarkPainter({required this.radio});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.black
      ..style = radio ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = (size.shortestSide / 9).clamp(1.0, 8.0);
    if (radio) {
      canvas.drawCircle(size.center(Offset.zero), size.shortestSide / 4, paint);
    } else {
      final w = size.width, h = size.height;
      canvas.drawPath(
        Path()
          ..moveTo(w * 0.22, h * 0.48)
          ..lineTo(w * 0.42, h * 0.73)
          ..lineTo(w * 0.78, h * 0.25),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.radio != radio;
}
