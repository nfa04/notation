# Fast ink on Android (test): comparing on the tablet

A test of a lower-latency way to draw the line while you write. Off by default. It only changes how the line is shown **while the pen is down**; the saved line is exactly the same.

How it works, in short: a see-through native layer (a `SurfaceView` using `GLFrontBufferedRenderer`, with `MotionEventPredictor` for the guess ahead) sits above the Flutter view. The activity passes every touch event to it first and then to Flutter as always (nothing is consumed), so the pen keeps working as before. When a line of the plain round pen begins, Flutter tells native colour, width and the pressure settings, and does not paint that line itself. After the pen is up and Flutter has painted the finished line, Flutter tells native to clear the layer.

Needs Android 10 or newer with OpenGL. Otherwise the setting does nothing and Flutter draws as usual.

## Switch it on

Settings, Stylus, "Fast ink on Android (test)". Turn "Predict ink" off while you test this (the native layer has its own guess ahead), and compare against "Predict ink" on with fast ink off.

The first line after switching on is still drawn by Flutter (the check whether native works happens then); the second one onward is native.

## Checklist

Use the plain round pen, black first, in a normal note page. Compare each item with the setting off, then on.

1. Slow writing: small letters, slow strokes. Does the line stay under the pen tip? Any gap or flicker?
2. Fast writing and quick scribbles: how far does the line trail the tip? Does the guess ahead overshoot at turns (a little spike that disappears)?
3. Colour: write with black, then a light colour, then a dark blue. At pen-up the line must keep its colour (no change, no flash).
4. Width: set a thin pen and a thick pen, write with light and hard pressure. The width while writing and the width after pen-up should match. Note any jump in thickness at pen-up. If the pressure feel differs, try changing "Pressure curve" and "Tilt thickens" and see whether both modes follow.
5. No jump at pen-up: watch the end of the line. It must not shift by a pixel, flash, or double (a brief darker line) when the layer clears.
6. Zoomed in (200 percent or more) and zoomed out: line width and position while writing against the finished line. Also after scrolling, and on a page that is not the first.
7. Palm resting on the screen while writing: the line is still only the pen's, nothing drawn by the palm, and the page does not scroll or zoom differently from before.
8. Fast successive lines (dotting i's, crossing t's): no line missing or cut, no old line staying behind on the layer.
9. Things that must be the same as without it: highlighter, brushes, the ruler, symmetry, the stabiliser, shapes and the eraser (all drawn by Flutter as always).
10. Switch the app to the background and back in the middle of the page: no stuck line left on the screen.

## What to report

Latency impression (better, same, worse) for items 1 and 2, any jump at items 3 to 5, and anything that looks different from the saved line. The width curve is matched by hand to the Dart plain pen; the Dart line is smoothed into a ribbon while native draws the raw points, so a tiny difference in how curves look at pen-up is expected, a visible jump is not.
