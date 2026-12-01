import 'package:flutter/material.dart';

/// What the theme's tap target size says about who is pointing: Material pads targets to 48 dp where a finger is the pointer
/// (Android, iOS, Fuchsia, and the settings for bigger targets) and shrinks them where a mouse is. Screens use this to keep their
/// small, dense look under a mouse and to give a finger the room it needs.
bool fingerFriendly(BuildContext context) => Theme.of(context).materialTapTargetSize == MaterialTapTargetSize.padded;

/// The least size of a target for a finger (48 dp), or [mouse] (default: none) where a mouse points.
double touchMin(BuildContext context, {double mouse = 0}) => fingerFriendly(context) ? kMinInteractiveDimension : mouse;

/// Compact where a mouse points, the normal size where a finger does (a compact button is below 48 dp even when padded).
VisualDensity compactForMouse(BuildContext context) => fingerFriendly(context) ? VisualDensity.standard : VisualDensity.compact;
