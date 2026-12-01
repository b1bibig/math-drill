// Chromium smoke test for Resources/KaTeX/recon.{html,js,css}: sanitizer, KaTeX, CSP, page breaks.
// Usage: node Tests/ReconLogic/recon-web.test.js   (needs the `playwright` package + Chromium)
const path = require('path');
const { chromium } = require('playwright');

const page1 = [
  '<div class="page-title">88쪽 · 명제</div>',
  '<div class="problem"><div class="header"><span><span class="num">001</span></span><span class="ref">쎈 0784</span></div>',
  '<p>$x\\lt a$ 이고 $$\\{1, 5\\}\\subset\\{1, 2, 5, 8\\}$$ 이다 <span style="color:red">[?]</span></p>',
  '<script>window.__pwned = 1</script>',
  '<img src="x" onerror="window.__pwned = 2">',
  '<img src="https://example.com/a.png">',
  '<a href="javascript:window.__pwned=3">link</a>',
  '<div onclick="window.__pwned=4" style="background:url(https://x)">styled</div>',
  '<iframe src="https://example.com"></iframe>',
  '<svg viewBox="0 0 10 10"><text x="1" y="5">$x$</text><path d="M0 0L5 5" marker-end="url(#a)"/>',
  '<foreignObject><div>fo</div></foreignObject></svg>',
  '<div class="fig-missing" data-desc="포물선">[그림 생략: 포물선]</div>',
  '</div>',
].join('');
const page2 = '<div class="problem"><p>둘째 쪽 $y^2$</p><div class="fig-crop"><img src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg=="></div></div>';

let failed = 0;
function check(cond, msg) { console.log(cond ? 'PASS' : 'FAIL', msg); if (!cond) failed++; }

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 493, height: 800 } });
  const consoleErrors = [];
  // CSP blocking the hostile on* attributes is the expected outcome (it reports while parsing); anything else is a bug.
  page.on('console', (m) => {
    if (m.type() === 'error' && !m.text().startsWith('Executing inline event handler violates')) consoleErrors.push(m.text());
  });
  const requests = [];
  page.on('request', (r) => { if (!r.url().startsWith('file:') && !r.url().startsWith('data:')) requests.push(r.url()); });

  const file = path.resolve(__dirname, '../../Resources/KaTeX/recon.html');
  await page.goto('file://' + file);
  const info = await page.evaluate(async (pages) => await window.renderRecon(pages, 'print'), [page1, page2]);

  check(info.pages === 2, 'two page sections');
  check(info.unknownMarks === 1, '[?] counted from text');
  check(info.figureSlots === 1, 'fig-missing slots counted');
  check(await page.evaluate(() => window.__pwned === undefined), 'no injected script or handler ran');
  check(await page.evaluate(() => document.querySelectorAll('#root script, #root iframe, #root a, #root foreignObject').length === 0), 'script/iframe/a/foreignObject removed');
  check(await page.evaluate(() => [...document.querySelectorAll('#root *')].every((el) => [...el.attributes].every((a) => !a.name.startsWith('on')))), 'no on* attributes left');
  check(await page.evaluate(() => [...document.querySelectorAll('#root img')].every((i) => i.getAttribute('src').startsWith('data:image/'))), 'only data:image img kept');
  check(await page.evaluate(() => document.querySelectorAll('#root img').length === 1), 'remote images dropped');
  check(await page.evaluate(() => !document.querySelector('#root [style*="url("]')), 'style with url() dropped');
  check(await page.evaluate(() => document.querySelector('#root path').getAttribute('marker-end') === 'url(#a)'), 'local marker ref kept');
  check(await page.evaluate(() => document.querySelectorAll('#root .katex').length >= 3), 'KaTeX rendered inline and display math');
  check(await page.evaluate(() => document.querySelector('#root svg text').textContent === '$x$'), 'math inside SVG left alone');
  check(await page.evaluate(() => !document.querySelector('#root .katex-error')), 'no KaTeX errors');
  check(requests.length === 0, 'no network requests (' + requests.join(', ') + ')');
  check(await page.evaluate(() => getComputedStyle(document.querySelectorAll('.recon-page')[1]).breakBefore === 'page'), 'second page breaks before');

  const pdf = await page.pdf({ format: 'A4', printBackground: true, margin: { top: '45px', bottom: '45px', left: '51px', right: '51px' } });
  const pdfPages = (pdf.toString('latin1').match(/\/Type\s*\/Page[^s]/g) || []).length;
  check(pdfPages === 2, 'A4 PDF has one sheet per short page (got ' + pdfPages + ')');
  if (process.argv[2]) require('fs').writeFileSync(process.argv[2], pdf);

  await page.evaluate(async (pages) => await window.renderRecon(pages, 'preview'), [page1]);
  check(await page.evaluate(() => document.documentElement.classList.contains('preview')), 'preview mode class');
  const posted = await page.evaluate(() => new Promise((resolve) => {
    window.webkit = { messageHandlers: { figTap: { postMessage: resolve } } };
    document.querySelector('.fig-missing').click();
  }));
  check(posted.page === 0 && posted.slot === 0, 'fig-missing tap posts page/slot');

  check(consoleErrors.length === 0, 'no console errors (' + consoleErrors.join(' | ') + ')');
  await browser.close();
  console.log(failed === 0 ? 'ALL PASS' : failed + ' FAILED');
  process.exit(failed === 0 ? 0 : 1);
})();
