import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

/// The yellow of a favourite's star: the same on a note card, in a list, in the editor's bar and in the selection bar, in both themes
/// (a deeper gold on the light paper, where a pale yellow would vanish, a brighter one on the dark).
Color favouriteStarColor(BuildContext context) => Theme.of(context).brightness == Brightness.dark ? const Color(0xFFFFD54A) : const Color(0xFFE0A100);

/// A favourite's star: filled and yellow when [on], an outline in [offColor] (the theme's default colour when null) when not.
class FavouriteStar extends StatelessWidget {
  final bool on;
  final double? size;
  final Color? offColor;
  const FavouriteStar({super.key, required this.on, this.size, this.offColor});

  @override
  Widget build(BuildContext context) => Icon(
        on ? Symbols.star_rounded : Symbols.star_outline_rounded,
        fill: on ? 1 : 0,
        size: size,
        color: on ? favouriteStarColor(context) : offColor,
      );
}
