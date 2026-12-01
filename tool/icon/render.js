// Renders <name>.svg to <name>.png (1024x1024, transparent) with Playwright's
// Chromium. Usage: node render.js icon icon_foreground ...
const { chromium } = require('playwright');
const fs = require('fs');
(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1024, height: 1024 }, deviceScaleFactor: 1 });
  for (const name of process.argv.slice(2)) {
    const svg = fs.readFileSync(name + '.svg', 'utf8');
    await page.setContent(`<html><body style="margin:0;background:transparent">${svg}</body></html>`);
    await page.locator('svg').screenshot({ path: name + '.png', omitBackground: true });
  }
  await browser.close();
})();
