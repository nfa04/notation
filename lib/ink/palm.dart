import 'package:flutter/gestures.dart';

/// A touch whose contact is this wide (the radius of its ellipse, in logical pixels, as the screen reports it; 0 when it cannot tell) is
/// a resting palm or the flat of a hand, not a fingertip: it does not write, and it is no finger of a two-finger gesture.
const palmRadius = 50.0;

/// Whether [e] is a palm, by the size of its contact (a pen and a mouse never are).
bool isPalmContact(PointerEvent e) => e.kind == PointerDeviceKind.touch && e.radiusMajor > palmRadius;
