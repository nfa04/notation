import 'package:flutter_test/flutter_test.dart';
import 'package:notes/screens/page_view_controller.dart';

void main() {
  group('zoom', () {
    test('is clamped to the limits of pages and of a canvas', () {
      expect(PageViewController.clampZoom(0.1), PageViewController.minZoom);
      expect(PageViewController.clampZoom(9), PageViewController.maxZoom);
      expect(PageViewController.clampZoom(1.7), 1.7);
      expect(PageViewController.clampZoom(0.01, infinite: true), PageViewController.minCanvasZoom);
      expect(PageViewController.clampZoom(20, infinite: true), PageViewController.maxCanvasZoom);
      expect(PageViewController.clampZoom(0.1, infinite: true), 0.1);
    });

    test('tells its listeners only when something changed', () {
      final c = PageViewController();
      var told = 0;
      c.addListener(() => told++);
      c.zoom = 1.0;
      c.zoomLocked = false;
      c.pinching = false;
      expect(told, 0);
      c.zoom = 2;
      c.zoomLocked = true;
      c.pinching = true;
      expect(told, 3);
      expect((c.zoom, c.zoomLocked, c.pinching), (2.0, true, true));
      c.dispose();
    });

    test('says when it is away from the normal size', () {
      final c = PageViewController();
      expect(c.zoomed, isFalse);
      c.zoom = 1.005;
      expect(c.zoomed, isFalse);
      c.zoom = 1.5;
      expect(c.zoomed, isTrue);
      c.dispose();
    });
  });

  group('fit and scale', () {
    test('the pages fit the paper, or what is left beside the room for comments', () {
      expect(PageViewController.fitWidth(paperWidth: 800, viewportWidth: 1600), 800);
      expect(PageViewController.fitWidth(paperWidth: 800, viewportWidth: 600), 600);
      expect(PageViewController.fitWidth(paperWidth: 800, viewportWidth: 1000, roomLeft: 210, roomRight: 210), 580);
    });

    test('a page is scaled by what fits and the zoom, a canvas by the window and the zoom', () {
      double scale({bool infinite = false, double zoom = 1, double fit = 400, double viewport = 400}) =>
          PageViewController.pageScale(infinite: infinite, zoom: zoom, paperWidth: 800, fitWidth: fit, viewportWidth: viewport, basePageWidth: 800);
      expect(scale(), 0.5);
      expect(scale(zoom: 2), 1.0);
      expect(scale(infinite: true, viewport: 1600), 1.0);
      expect(scale(infinite: true, viewport: 400, zoom: 2), 1.0);
    });
  });

  group('which pages are in view', () {
    // three pages 400, 600 and 400 units high, shown at half size (200, 300 and 200 pixels) with a 24 unit gap (12 pixels) below each:
    // they stand at 0, 212 and 524 pixels
    double heightOf(int i) => const [400.0, 600.0, 400.0][i];
    (int, double) visible(double offset, {double banner = 0, double ruler = 0}) =>
        PageViewController.visiblePage(offset: offset, scale: 0.5, pageCount: 3, shownHeight: heightOf, bannerExtent: banner, rulerExtent: ruler);
    (int, int) screen(double offset, double viewport, {double banner = 0, double ruler = 0}) => PageViewController.screenPages(
        offset: offset, viewport: viewport, scale: 0.5, pageCount: 3, shownHeight: heightOf, bannerExtent: banner, rulerExtent: ruler);

    test('a page is the one in view until 100 pixels of it or less are left on screen', () {
      expect(visible(0), (0, 0.0));
      expect(visible(-5), (0, 0.0)); // (a bounce past the top)
      expect(visible(30), (0, 60.0)); // 30 pixels down is 60 units
      expect(visible(99).$1, 0); // (101 pixels of page 0 are left)
      expect(visible(100).$1, 1); // (exactly 100: no longer more than 100)
    });

    test('goes down through the pages by their size and the gap, and says how far down the page the screen starts', () {
      expect(visible(300), (1, 176.0)); // (300 - 212) pixels down page 1
      expect(visible(411).$1, 1);
      expect(visible(412).$1, 2); // (page 1 ends at 512, which is not more than 100 pixels past 412)
      expect(visible(1000), (2, 952.0)); // (the last page is always one that can be in view)
    });

    test('a banner above the pages and a ruler above each move them down', () {
      expect(visible(0, banner: 300), (0, 0.0));
      expect(visible(250, banner: 300, ruler: 20), (0, 0.0)); // (the page starts 320 pixels down)
      expect(visible(400, banner: 300, ruler: 20), (0, 160.0)); // (400 - 320 = 80 pixels, 160 units; 120 pixels of it are left)
      expect(visible(430, banner: 300, ruler: 20).$1, 1); // (only 90 pixels of page 0 are left)
    });

    test('no pages: the first', () {
      expect(PageViewController.visiblePage(offset: 0, scale: 1, pageCount: 0, shownHeight: heightOf), (0, 0.0));
      expect(PageViewController.screenPages(offset: 0, viewport: 500, scale: 1, pageCount: 0, shownHeight: heightOf), (0, 0));
    });

    test('the pages that touch the screen, first to last', () {
      expect(screen(0, 100), (0, 0));
      expect(screen(0, 212), (0, 0)); // (page 1 starts exactly where the screen ends)
      expect(screen(0, 300), (0, 1));
      expect(screen(250, 50), (1, 1)); // 250..300 is all inside page 1
      expect(screen(250, 400), (1, 2));
      expect(screen(1000, 100), (0, 0)); // (past the end: nothing touches)
    });

    test('the screen also counts the room of the banner and of the rulers', () {
      // banner 100, ruler 20: the pages stand at 100, 332 and 664
      expect(screen(0, 150, banner: 100, ruler: 20), (0, 0));
      expect(screen(0, 400, banner: 100, ruler: 20), (0, 1));
      expect(screen(0, 800, banner: 100, ruler: 20), (0, 2));
    });
  });
}
