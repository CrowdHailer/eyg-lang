// Open the exact offline assets packaged in the APK, at a phone viewport.
import {chromium} from 'playwright-core';
import assert from 'node:assert/strict';
const browser=await chromium.launch({executablePath:process.env.CHROMIUM});
try {
  const page=await browser.newPage({viewport:{width:393,height:700}}), errors=[];
  page.on('pageerror',e=>errors.push(String(e)));
  await page.goto(new URL('../build/apk/assets/index.html',import.meta.url).href);
  await page.getByText('Write EYG…',{exact:false}).first().waitFor();
  await page.locator('#terminal').click();
  await page.keyboard.type('n42');await page.keyboard.press('Enter');
  await page.keyboard.press('Enter');
  await page.getByText('= 42',{exact:false}).first().waitFor();
  assert.deepEqual(errors,[]);
} finally { await browser.close() }
