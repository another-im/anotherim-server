/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 *
 * web-invite.mjs -- an account made in the web client by an invitation's link for a browser, the second line of
 * invite.sh (tests/web.sh runs it):
 *
 *   node web-invite.mjs https://web.DOMAIN/ ANN PASSWORD FIRST NAMED SHOTS
 *
 * FIRST is the line invite.sh printed; NAMED the same for an invitation that names nora, or empty. Each case is a person
 * with a new browser: the link asks, the form comes, the account is made and connected; the same link again is
 * refused; a named one has the name filled in and fixed; ann's own link for a contact makes the account too, and
 * adds her. A line a check, ok or FAIL; the exit code is 1 after a FAIL.
 */
import { person, check, failed, s } from './browser.mjs';

const [url, ann, annPassword, first, named, shots] = process.argv.slice(2);
const domain = ann.split('@')[1];
const step = async (what, who, f) => { const p = await person(who, shots); try { await f(p); check(what, true); } catch (e) { check(what, false, String(e.message).slice(0, 1200)); await p.shot('failed').catch(() => 0); } p.close(); };
const app = `await until(() => store()?.state.accountsKnown, 180000, 'the app');`;
const yes = `const q = await until(() => store().ui.state.dialog, 60000, 'the question'); q.resolve(true);`;
const form = `const f = (await until(() => { const d = all('aim-data-form')[0]; return d?.form && d; }, 60000, 'the form')).shadowRoot;`;
const make = (name) => `${form} ${name ? `type(f.querySelector('[name=username]'), ${s(name)});` : ''}
    for (const i of f.querySelectorAll('input[type=password]')) type(i, 'a-long-password');
    (await until(() => all('.register-go').find((b) => !b.disabled), 5000, 'Create account')).click();`;
const connected = (jid) => `await until(() => store().state.connState[${s(jid)}] === 'connected', 90000, 'the connection');`;
const join = async (p, link, name) => { await p.go(link); await p.run(`${app} ${yes} ${make(name)} ${connected(name + '@' + domain)} return 1;`, 340_000); };

await step('the link of invite.sh for a browser: an account made in the page, and in', 'carl', (p) => join(p, first, 'carl'));
await step('the same link again is refused, in words', 'dora', async (p) => {
    await p.go(first);
    await p.run(`${app} ${yes} await until(() => all('.register-error').length, 60000, 'a refusal'); if (all('.register-go').length) throw new Error('the form is there all the same: ' + text().slice(0, 400)); return 1;`, 340_000);
});
if (named) await step('one that names nora: the name is there and fixed, and she is in', 'nora', async (p) => {
    await p.go(named);
    await p.run(`${app} ${yes} ${form} await nap(500); const i = f.querySelector('[name=username]'); if (i.value !== 'nora' || !i.readOnly) throw new Error('the name: ' + i.value + ', ' + i.readOnly); return 1;`, 340_000);
    await p.run(`${make('')} ${connected('nora@' + domain)} return 1;`, 160_000);
});
let contact = '';
await step(`${ann}'s own link, for a contact of hers`, 'ann', async (p) => {
    await p.go(url);
    contact = await p.run(`${app} store().signIn(${s(ann)}, ${s(annPassword)}, '', {}); ${connected(ann)} await nap(2500);
        return await store().backend.request('register', 'invite', { acc: ${s(ann)} });`, 300_000);
    if (!/^xmpp:.*preauth=/.test(contact)) throw new Error('the link: ' + contact);
});
if (contact) await step('  makes an account, and she is its contact', 'emil', async (p) => {
    await join(p, `${url}i/#${encodeURIComponent(contact)}`, 'emil');
    await p.run(`await until(async () => (await store().backend.request('roster', 'get', { acc: ${s('emil@' + domain)} })).some((x) => x.jid === ${s(ann)}), 20000, 'the contact'); return 1;`);
});
process.exit(failed ? 1 : 0);
