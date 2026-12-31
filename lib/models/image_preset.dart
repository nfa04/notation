import 'dart:ui' as ui;

/// The sizes a page can be exported as a picture in.
enum ImagePreset {
  web('Web', 'Light, for a message or a web page: 1000 pixels across', width: 1000),
  screen('Screen', 'Sharp on a screen: 1600 pixels across', width: 1600),
  print('Print', 'For paper: 300 dots per inch at the size of the page', dpi: 300),
  square('Square', 'A post: 1080 × 1080 pixels, the page in the middle', fitted: ui.Size(1080, 1080)),
  slide('Slide', 'A slide or a video: 1920 × 1080 pixels, the page in the middle', fitted: ui.Size(1920, 1080)),
  tall('Tall', 'A story or a phone screen: 1080 × 1920 pixels, the page in the middle', fitted: ui.Size(1080, 1920));

  final String label;

  /// What the choice means, as a sentence.
  final String hint;

  /// How many pixels across the picture is (0: not set by that).
  final int width;

  /// How many dots per inch the page has (0: not set by that).
  final int dpi;

  /// The size of the picture when it is a fixed one that the page is fitted into (null: the picture is as big as the page).
  final ui.Size? fitted;

  const ImagePreset(this.label, this.hint, {this.width = 0, this.dpi = 0, this.fitted});
}
