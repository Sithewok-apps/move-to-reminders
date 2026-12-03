// Builds the App Store screenshots (1320x2868) from raw phone screenshots plus a headline.
const { chromium } = require('playwright');
const path = require('path');
const fs = require('fs');
const shots = [
  ['raw-1-lists.png',  'Move your To Do lists<br>into Reminders', 'Sign in, pick your lists, tap once.'],
  ['raw-2-done.png',   'One tap.<br>Nothing copied twice.', 'Run it again later. Only new tasks come over.'],
  ['raw-3-result.png', 'Dates, repeats and<br>steps come too', 'Everything lands in the Reminders app you already have.'],
];
(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1320, height: 2868 }, deviceScaleFactor: 1 });
  for (let i = 0; i < shots.length; i++) {
    const [file, head, sub] = shots[i];
    await page.setContent(`<html><body style="margin:0;width:1320px;height:2868px;overflow:hidden;
      background:linear-gradient(165deg,#0a84ff 0%,#0647c9 55%,#04246b 100%);font-family:Inter,sans-serif;color:#fff;text-align:center">
      <div style="padding:150px 70px 0;font-weight:800;font-size:104px;line-height:1.08;letter-spacing:-2px">${head}</div>
      <div style="padding:36px 90px 0;font-weight:500;font-size:50px;line-height:1.25;opacity:.88;text-wrap:balance">${sub}</div>
      <div style="position:absolute;left:150px;top:640px;width:1020px;height:2216px;border-radius:120px;background:#000;
        box-shadow:0 40px 120px rgba(0,0,0,.45);border:14px solid #1c1c1e;overflow:hidden;box-sizing:content-box;margin-left:-14px">
        <img src="data:image/png;base64,${fs.readFileSync(path.resolve(__dirname, file)).toString('base64')}" style="width:1020px;display:block">
      </div></body></html>`);
    await page.waitForFunction(() => [...document.images].every(i => i.complete && i.naturalWidth > 0));
    await page.screenshot({ path: `store-${i + 1}.png` });
  }
  await browser.close();
})();
// App Store Connect's main iPhone slot ("medium display") wants 1206x2622: resize store-N.png to store-medium-N.png with PIL.
