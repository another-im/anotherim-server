// Copyright (c) 2026 Another Foundation MTÜ
// SPDX-License-Identifier: MPL-2.0
// nextcloud-web.mjs: a person at Nextcloud's page in a real browser, for
// tests/nextcloud-web.sh (Playwright's headless Chromium):
//
//   nextcloud-web.mjs files URL ADDRESS PASSWORD DIR   signs in, uploads every file of DIR by the page's own
//                                                      button, opens the pages a person opens
//   nextcloud-web.mjs grant URL ADDRESS PASSWORD       URL is what an app opens (Login Flow v2): signs in, grants
//
// Every address the page asks for must be URL's host. A line a check.
import { readdirSync } from 'fs';
import { createRequire } from 'module';
const { chromium } = createRequire('/opt/pw/')('playwright');

const [mode, url, address, password, dir] = process.argv.slice(2);
let failed = false;
const check = (what, ok, seen = '') => { failed ||= !ok; console.log(`${ok ? 'ok  ' : 'FAIL'}  ${what}${ok || !seen ? '' : ': ' + seen}`); };
const browser = await chromium.launch({ args: ['--disable-dev-shm-usage'] });
const context = await browser.newContext({ ignoreHTTPSErrors: true, locale: 'en-US', viewport: { width: 1280, height: 2400 } });     // (the list draws only the rows that fit)
const page = await context.newPage();
const host = new URL(url).host, others = new Set(), errors = [], bad = [];
context.on('request', (r) => { if (/^(http|ws)/.test(r.url()) && new URL(r.url()).host !== host) others.add(r.url()); });
context.on('response', (r) => { if (r.status() >= 500) bad.push(r.status() + ' ' + r.url()); });
page.on('pageerror', (e) => errors.push(String(e).slice(0, 200)));
page.on('console', (m) => { if (m.type() === 'error') console.log('      console: ' + m.text().slice(0, 200)); });
const shot = async (n) => { if (process.env.SHOTS) await page.screenshot({ path: `${process.env.SHOTS}/${mode}-${n}.png` }); };
const signIn = async () => {
    await page.locator('input[name=user]').fill(address);
    await page.locator('input[name=password]').fill(password);
    await page.locator('button[type=submit]').first().click();
};
try {
    await page.goto(url, { waitUntil: 'load' });
    if (mode === 'grant') {
        await page.getByRole('button', { name: /log in/i }).or(page.getByRole('link', { name: /log in/i })).first().click();
        await signIn();
        const grant = page.getByRole('button', { name: /grant access/i });
        await grant.waitFor({ timeout: 60000 }); await shot('1');
        await grant.click();
        await page.getByText(/account connected|you can close/i).first().waitFor({ timeout: 60000 }); await shot('2');
        check('an app opens the page, the person signs in and grants access', true);
    } else {
        await shot('1'); await signIn();
        await page.waitForURL(/apps\/files/, { timeout: 60000 });
        check('address and password typed into the page: on to the files', true);
        const names = readdirSync(dir).sort();
        await page.locator('.files-list, .files-list__header').first().waitFor({ timeout: 60000 });
        await page.waitForTimeout(3000); await shot('2');
        await page.locator('.files-list__header input[type=file], input[type=file][data-cy-upload-picker-input]').first().setInputFiles(names.map((n) => dir + '/' + n));
        for (const n of names) await page.locator(`[data-cy-files-list-row-name="${n}"]`).waitFor({ timeout: 240000 });
        await page.waitForFunction(() => !document.querySelector('[data-cy-upload-picker] progress'), null, { timeout: 60000 }).catch(() => 0);
        await shot('3');
        check(`${names.length} files sent by the page's own button are in the list`, true);
        for (const p of ['settings/user', 'settings/user/security', 'apps/files/trashbin']) {
            const r = await page.goto(new URL('/index.php/' + p, url).href, { waitUntil: 'load' });
            await page.waitForTimeout(1500);
            check(`the page ${p}`, r.status() === 200, String(r.status()));
        }
        await shot('4');
    }
} catch (e) { await shot('failed').catch(() => 0); check(mode, false, String(e.message).slice(0, 900) + ' at ' + page.url()); }
check('nobody asked but ' + host, !others.size, [...others].join(' '));
check('no answer of 5xx', !bad.length, bad.join(' '));
check('no error thrown in the page', !errors.length, errors.join(' | '));
await browser.close();
process.exit(failed ? 1 : 0);
