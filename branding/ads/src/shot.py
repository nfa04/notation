from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    b=p.chromium.launch()
    for n,w,h in(('d',1360,900),('m',390,844)):
        g=b.new_page(viewport={'width':w,'height':h}); g.goto('file:///content/gal/index.html'); g.wait_for_timeout(800)
        g.evaluate("document.querySelectorAll('img').forEach(i=>i.loading='eager')"); g.wait_for_timeout(1500)
        print(n,g.evaluate("[document.documentElement.scrollWidth,innerWidth,document.body.scrollHeight]")); g.screenshot(path=f'/content/g_{n}.png',full_page=True)
print('SHOT_DONE')
