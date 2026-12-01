const { chromium } = require('playwright');
(async () => {
  const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: 800, height: 600 }, deviceScaleFactor: 1 });
  await p.goto('file://' + process.argv[2]);
  await p.waitForTimeout(2500);
  await p.screenshot({ path: process.argv[3], fullPage: true });
  await p.pdf({ path: process.argv[4], format: 'A4', printBackground: true });
  await b.close();
})();
