// A browser on ejabberd_captcha's web proof of work (no script runs it now):
// Playwright's headless Chromium opens the page and lets the page's own
// script solve it; nothing here computes a hash.
//
//   solve.mjs page URL [phone] [send]
//       opens a challenge's page (as a phone with `phone`), waits for the
//       page's script to show the answer and prints `secure context:
//       yes|no`, `webcrypto: yes|no`, `digits: N` (how many the hash must
//       end with), `status: TEXT` (the page's line once the script runs), `shown: ANSWER` (to be pasted into a client's
//       field), `send button: yes|no`; with `send` it presses the page's
//       Send and prints `posted: counter=N` and `answer: STATUS TEXT` (the
//       server's answer to it); then `csp violations: N` and `seconds: S`.
//   solve.mjs register URL USER PASSWORD
//       opens mod_register_web's new-account page, fills the form in and
//       submits it at once, before the proof of work is solved: `status at
//       submit: TEXT`, `posted: counter=N`, `register: STATUS TEXT`,
//       `csp violations: N`, `seconds: S`.
//
// HOSTS (MAP rules for Chromium's resolver, e.g. "MAP deb.test 127.0.0.1")
// sends the test domain to the server; its certificate is not checked.
// SHOT=FILE saves a screenshot of the page with its answer shown.
import { createRequire } from 'module';
const { chromium, devices } = createRequire('/opt/pw/')('playwright');

const [mode, url, ...rest] = process.argv.slice(2);
const args = ['--disable-dev-shm-usage'];
if (process.env.HOSTS) args.push('--host-resolver-rules=' + process.env.HOSTS);
const browser = await chromium.launch({ args });
const options = { ignoreHTTPSErrors: true };
if (mode === 'page' && rest.includes('phone')) Object.assign(options, devices['Pixel 7']);
const context = await browser.newContext(options);
const page = await context.newPage();
let violations = 0;
page.on('console', (m) => {
  if (m.type() === 'error' && /Content Security Policy|Refused to/.test(m.text())) violations++;
});
let posted = 'none';
page.on('request', (r) => {
  if (r.method() === 'POST') {
    const m = /(?:^|&)counter=([^&]*)/.exec(r.postData() || '');
    posted = m ? 'counter=' + decodeURIComponent(m[1]) : 'no counter';
  }
});
const t0 = Date.now();
const answered = page.waitForResponse((r) => r.request().method() === 'POST', { timeout: 115000 });
answered.catch(() => {});
await page.goto(url);
const say = (k, v) => console.log(k + ': ' + v);
if (mode === 'page') {
  say('secure context', (await page.evaluate(() => window.isSecureContext)) ? 'yes' : 'no');
  say('webcrypto', (await page.evaluate(() => !!(window.crypto && window.crypto.subtle))) ? 'yes' : 'no');
  say('digits', ((await page.getAttribute('#pow', 'data-label')) || '').length);
  say('status', (await page.textContent('#pow-status')).trim());
  await page.waitForSelector('#pow-answer', { state: 'visible', timeout: 110000 });
  say('shown', await page.inputValue('#pow-answer'));
  const send = await page.$('#pow-send');
  say('send button', send ? 'yes' : 'no');
  if (process.env.SHOT) await page.screenshot({ path: process.env.SHOT, fullPage: true });
  if (!rest.includes('send')) {
    say('csp violations', violations);
    say('seconds', Math.round((Date.now() - t0) / 1000));
    await browser.close();
    process.exit(0);
  }
  await page.click('#pow-send');
} else if (mode === 'register') {
  const [user, password] = rest;
  await page.fill('input[name=username]', user);
  await page.fill('input[name=password]', password);
  await page.fill('input[name=password2]', password);
  await page.click('input[type=submit]');
  say('status at submit', (await page.textContent('#pow-status')).trim());
} else {
  throw new Error('mode: page or register');
}
try {
  const r = await answered;
  const text = (await r.text()).replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim();
  say('posted', posted);
  say(mode === 'page' ? 'answer' : 'register', r.status() + ' ' + text);
} catch (e) {
  say('posted', posted);
  say(mode === 'page' ? 'answer' : 'register', 'none (' + e.message.split('\n')[0] + ')');
}
say('csp violations', violations);
say('seconds', Math.round((Date.now() - t0) / 1000));
await browser.close();
