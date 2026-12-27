// A phone's browser on a picture's page (tests/captcha-image.sh): the picture is drawn, whatever the page's policy, a
// person types the text. picture.mjs URL TEXT; HOSTS as in solve.mjs. SHOT=FILE saves a screenshot.
import { createRequire } from 'module';
const { chromium, devices } = createRequire('/opt/pw/')('playwright');
const [url, text] = process.argv.slice(2);
const args = ['--disable-dev-shm-usage'];
if (process.env.HOSTS) args.push('--host-resolver-rules=' + process.env.HOSTS);
const browser = await chromium.launch({ args });
const context = await browser.newContext({ ignoreHTTPSErrors: true, colorScheme: 'dark', ...devices['Pixel 7'] });
const page = await context.newPage();
let violations = 0;
page.on('console', (m) => { if (m.type() === 'error' && /Content Security Policy|Refused to/.test(m.text())) violations++; });
const elsewhere = [];
page.on('request', (r) => { if (new URL(r.url()).host !== new URL(url).host) elsewhere.push(r.url()); });
await page.goto(url);
const size = await page.evaluate(() => { const i = document.querySelector('img'); return i.naturalWidth + 'x' + i.naturalHeight; });
console.log('picture: ' + size);
if (process.env.SHOT) await page.screenshot({ path: process.env.SHOT });
await page.fill('input[name=key]', text);
const [answer] = await Promise.all([page.waitForResponse((r) => r.request().method() === 'POST'), page.click('input[type=submit]')]);
console.log('answer: ' + answer.status() + ' ' + (await page.textContent('body')).trim());
console.log('asked elsewhere: ' + elsewhere.length + ', csp violations: ' + violations);
await browser.close();
