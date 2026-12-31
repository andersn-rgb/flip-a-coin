const { chromium } = require('playwright');
(async () => {
  const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: 402, height: 874 }, deviceScaleFactor: 3 });
  const names = ['1-start','2-guess-streak','3-milestone','4-game-over','5-top-10'];
  for (let i = 1; i <= 5; i++) {
    await p.goto('file:///tmp/shots/screens.html?s=' + i);
    await p.waitForTimeout(300);
    await p.screenshot({ path: `/tmp/shots/${names[i-1]}.png` });
  }
  await b.close();
})();
