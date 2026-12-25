/*
 * web.mjs -- two people in the web client, each in a headless Chromium
 * (tests/web.sh runs it in an image with node and chromium):
 *
 *   node web.mjs https://web.DOMAIN/ ANN PASSWORD BOB PASSWORD FILE SHOTS
 *
 * Each opens the page, types address and password into its own form, nothing
 * else, and is in; they add each other; ann writes to bob and he answers; with FILE (a picture) she
 * sends it and it is drawn at his side. Every address a page or a worker of
 * it asks for is noted: none may lie outside DOMAIN. No error in the console
 * but the client's own log lines below that level. A picture that went
 * up for a draft and is taken out of it stays on the server. A line a check, ok or
 * FAIL; the exit code is 1 after a FAIL.
 */
import { spawn } from 'node:child_process';
import { mkdtemp, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [url, ann, annPassword, bob, bobPassword, file, shots] = process.argv.slice(2);
const domain = ann.split('@')[1];
const s = JSON.stringify;
let failed = false;
const check = (what, ok, seen = '') => { failed ||= !ok; console.log(`${ok ? 'ok  ' : 'FAIL'}  ${what}${ok || !seen ? '' : ': ' + seen}`); };

const HELPERS = `
const all = (sel, root = document, out = []) => { out.push(...root.querySelectorAll(sel)); for (const el of root.querySelectorAll('*')) if (el.shadowRoot) all(sel, el.shadowRoot, out); return out; };
const one = (sel) => all(sel).find((e) => e.getClientRects().length) || null;
const text = () => { let o = ''; const walk = (n) => { if (n.nodeType === 3) o += n.data + ' '; else if (!['STYLE', 'SCRIPT', 'svg'].includes(n.tagName)) for (const c of (n.shadowRoot || n).childNodes) walk(c); }; walk(document.body); return o.replace(/\\s+/g, ' ').trim(); };
const nap = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (f, ms, what) => { const end = Date.now() + ms; for (;;) { const v = await f(); if (v) return v; if (Date.now() > end) throw new Error(what + ' did not come: ' + text().slice(0, 500)); await nap(200); } };
const type = (el, v) => { el.focus(); Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(el, v); el.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true })); el.dispatchEvent(new Event('change', { bubbles: true, composed: true })); };
const store = () => document.querySelector('aim-app-shell').store;
const open = async (jid) => { const st = store(); const row = st.state.chats.find((c) => c.jid === jid); await st.openChat(row ? row.jid : jid, st.state.activeAccount); };
const said = () => (store().state.messages || []);
`;

async function person(name) {
    const browser = spawn('chromium', ['--headless=new', '--disable-gpu', '--no-sandbox', '--remote-debugging-port=0', '--window-size=1280,900',
        `--user-data-dir=${await mkdtemp(join(tmpdir(), name + '-'))}`, '--disable-background-networking', '--disable-component-update', '--disable-sync', '--no-first-run',
        `--ignore-certificate-errors-spki-list=${process.env.SPKI}`, 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
    const at = await new Promise((ok, no) => { let b = ''; const t = setTimeout(() => no(new Error('no browser: ' + b.slice(-800))), 60_000);
        browser.stderr.setEncoding('utf8').on('data', (c) => { b += c; const m = b.match(/DevTools listening on (ws:\S+)/); if (m) { clearTimeout(t); ok(m[1]); } }); });
    const ws = new WebSocket(at);
    await new Promise((ok, no) => { ws.onopen = ok; ws.onerror = () => no(new Error('no browser')); });
    let n = 0; const waiting = new Map(), asked = new Set(), errors = [], puts = new Map(), urls = new Map(), answers = []; let loaded = () => {};
    const send = (method, params = {}, sessionId, ms = 60_000) => new Promise((ok, no) => { const id = ++n; const t = setTimeout(() => no(new Error(method + ' did not answer')), ms); waiting.set(id, [ok, no, t]); ws.send(s({ id, method, params, sessionId })); });
    const watch = (id) => send('Target.setAutoAttach', { autoAttach: true, waitForDebuggerOnStart: true, flatten: true }, id).catch(() => 0);
    ws.onmessage = (ev) => { const m = JSON.parse(ev.data);
        if (m.id) { const [ok, no, t] = waiting.get(m.id) ?? []; waiting.delete(m.id); clearTimeout(t); if (ok) m.error ? no(new Error(m.error.message)) : ok(m.result); return; }
        if (m.method === 'Network.requestWillBeSent') asked.add(m.params.request.url);
        if (m.method === 'Network.requestWillBeSent' && m.params.request.method === 'PUT') puts.set(m.params.requestId, m.params.request.url);
        if (m.method === 'Runtime.exceptionThrown') errors.push(m.params.exceptionDetails.exception?.description ?? m.params.exceptionDetails.text);
        if (m.method === 'Runtime.consoleAPICalled' && ['error', 'assert'].includes(m.params.type)) errors.push(m.params.args.map((x) => x.value ?? x.description).join(' '));
        if (m.method === 'Log.entryAdded' && m.params.entry.level === 'error') errors.push(m.params.entry.text + ' ' + (m.params.entry.url ?? ''));
        if (m.method === 'Network.requestWillBeSent') urls.set(m.params.requestId, m.params.request.method + ' ' + m.params.request.url);
        if (m.method === 'Network.responseReceivedExtraInfo') answers.push([m.params.requestId, m.params.statusCode]);
        if (m.method === 'Network.webSocketCreated') asked.add(m.params.url);
        if (m.method === 'Page.loadEventFired') loaded();
        // a worker of the page: listened to from its first step on
        if (m.method === 'Target.attachedToTarget' && m.params.waitingForDebugger) { const w = m.params.sessionId; for (const [c, p] of [['Network.enable', {}], ['Runtime.enable', {}], ['Log.enable', {}], ['Runtime.runIfWaitingForDebugger', {}]]) send(c, p, w).catch(() => 0); void watch(w); } };
    const { targetId } = await send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
    for (const d of ['Page', 'Runtime', 'Log', 'Network', 'DOM']) await send(d + '.enable', {}, sessionId);
    await watch(sessionId);
    const run = async (body, ms = 90_000, returnByValue = true) => { const r = await send('Runtime.evaluate', { awaitPromise: true, returnByValue, userGesture: true, expression: `(async () => { ${HELPERS}\n${body} })()` }, sessionId, ms + 10_000);
        if (r.exceptionDetails) throw new Error(`${name}: ` + (r.exceptionDetails.exception?.description ?? r.exceptionDetails.text).split('\n    at ')[0]); return returnByValue ? r.result.value : r.result; };
    return { name, asked, errors, puts, answered: (what) => answers.filter(([id]) => urls.get(id) === what).map(([, c]) => c), run, send: (m, p) => send(m, p, sessionId), close: () => browser.kill('SIGKILL'),
        go: async (to) => { const done = new Promise((r) => { loaded = r; }); await send('Page.navigate', { url: to }, sessionId); await done; },
        shot: async (x) => { if (shots) await writeFile(join(shots, `${name}-${x}.png`), Buffer.from((await send('Page.captureScreenshot', { format: 'png' }, sessionId)).data, 'base64')); } };
}

async function signIn(p, jid, password) {
    await p.go(url);
    await p.run(`await until(() => { const r = document.querySelector('aim-app-shell')?.shadowRoot; return r && !r.querySelector('.gate') && text(); }, 180000, 'the app'); return 1;`, 190_000);
    await p.shot('1-page');
    // the ways in, as the page offers them: "I have an account", then the password form
    await p.run(`for (let i = 0; i < 8 && !one('#pw'); i++) { (one('button.have') || one('button.use-password') || one('button.xmpp') || one('button.oauth'))?.click(); await nap(700); }
        type(await until(() => one('#address'), 5000, 'the address field'), ${s(jid)});
        type(await until(() => one('#pw'), 5000, 'the password field'), ${s(password)}); return 1;`);
    await p.shot('2-typed');
    await p.run(`(await until(() => all('button.login').find((b) => !b.disabled), 5000, 'the button')).click();
        await until(() => store().state.connState[${s(jid)}] === 'connected', 60000, 'the connection'); return 1;`, 70_000);
    await p.shot('3-in');
}

const people = [];
const step = async (what, f) => { try { await f(); check(what, true); return true; } catch (e) { check(what, false, String(e.message).slice(0, 1500)); for (const p of people) await p.shot('failed').catch(() => 0); return false; } };
const a = await person('ann'), b = await person('bob'); people.push(a, b);
const inA = await step(`${ann} opens ${url}, types address and password, and is in`, () => signIn(a, ann, annPassword));
const inB = inA && await step(`so does ${bob}`, () => signIn(b, bob, bobPassword));
const write = (p, to, body) => p.run(`await open(${s(to)}); store().send(${s(body)}, '', [], {}); await until(() => said().find((m) => m.is_outgoing && m.content?.body === ${s(body)} && !m.error), 20000, 'the message sent'); return 1;`);
const read = (p, from, body) => p.run(`await until(() => store().state.chats.find((c) => c.jid === ${s(from)}), 45000, 'the chat'); await open(${s(from)}); await until(() => said().find((m) => !m.is_outgoing && m.content?.body === ${s(body)}), 45000, 'the message'); return 1;`, 100_000);
if (inB) {
    // contacts of each other: a stranger's message waits behind a question
    for (const [p, q] of [[a, bob], [b, ann], [a, bob]]) await p.run(`store().backend.notify('roster', 'add', { acc: store().state.activeAccount, jid: ${s(q)} }); await nap(1500); return 1;`);
    await step('she writes to him and he reads it', async () => { await write(a, bob, 'hello from the browser'); await read(b, ann, 'hello from the browser'); });
    await step('he answers', async () => { await write(b, ann, 'and back'); await read(a, bob, 'and back'); });
    if (file) await step('she sends a picture and he sees it', async () => {
        await a.run(`await open(${s(bob)}); await until(() => all('input[type=file]').length, 10000, 'the composer'); return 1;`);
        const input = await a.run(`return all('input[type=file]').find((e) => e.multiple);`, 10_000, false);
        await a.send('DOM.setFileInputFiles', { files: [file], objectId: input.objectId });
        await a.run(`await until(() => { if (said().find((m) => m.is_outgoing && m.content?.attachments?.some((x) => x.url))) return true; one('button.send:not([disabled])')?.click(); return false; }, 60000, 'the picture sent'); return 1;`, 70_000);
        await b.run(`await open(${s(ann)}); await until(() => said().find((m) => !m.is_outgoing && m.content?.attachments?.length), 45000, 'the picture');
            await until(() => all('img, canvas', all('aim-message-row').at(-1)?.shadowRoot ?? document).some((i) => (i.naturalWidth || i.width) >= 64 && i.getClientRects().length), 45000, 'its drawing'); return 1;`, 100_000);
        await b.shot('4-picture');
    });
}
if (inB) {
    const errors = people.flatMap((p) => p.errors.filter((e) => !/^\[\S+ \S+ (warning|notice|info|debug)\]/.test(e)).map((e) => p.name + ': ' + String(e).slice(0, 300)));
    check("no error in the pages' console", !errors.length, [...new Set(errors)].join(' | '));
}
if (inB && file) await step('a file that went up for a draft and is taken out of it stays on the server', async () => {
    // 0.11-rc2 never deletes such a file (one sent from another device could be
    // lost); its trial did, after ten minutes, here two seconds. A client that
    // deletes it again turns this check round.
    await a.run(`const real = window.setTimeout; window.setTimeout = (f, ms, ...r) => real(f, ms === 600000 ? 2000 : ms, ...r); await open(${s(bob)}); return 1;`);
    const had = a.puts.size;
    const input = await a.run(`return all('input[type=file]').find((e) => e.multiple);`, 10_000, false);
    await a.send('DOM.setFileInputFiles', { files: [file], objectId: input.objectId });
    for (let i = 0; i < 90 && a.puts.size === had; i++) await new Promise((r) => setTimeout(r, 1000));
    if (a.puts.size === had) throw new Error('nothing went up for the draft');
    await new Promise((r) => setTimeout(r, 5000));
    await a.shot('5-draft');
    const at = [...a.puts.values()].at(-1).replace(/\?.*/, '');
    // the status off the wire: an answer without the CORS header is none to the page
    const there = async () => { const had = a.answered('GET ' + at).length; await a.run(`await fetch(${s(at)}, { cache: 'no-store' }).catch(() => 0); return 1;`); await new Promise((r) => setTimeout(r, 300)); return a.answered('GET ' + at)[had]; };
    const before = await there();
    const cross = `all('button').find((x) => /^Remove/.test(x.getAttribute('aria-label') || x.title || '') && x.getClientRects().length)`;
    await a.run(`(await until(() => ${cross}, 5000, 'the cross')).click(); await until(() => !${cross}, 5000, 'the end of the tile'); return 1;`);
    let after = before;
    for (let i = 0; i < 15 && after === before; i++) { await new Promise((r) => setTimeout(r, 1000)); after = await there(); }
    console.log(`      the draft's file: ${before}, then ${after}: ${before !== 200 ? 'it was never there' : after === 200 ? 'it stays' : [404, 410].includes(after) ? 'DELETED' : 'no clear answer'}`);
    if (before !== 200 || after !== 200) throw new Error(`${before}, then ${after}`);
});
const hosts = [...new Set([...a.asked, ...b.asked].filter((u) => /^(https?|wss?):/.test(u)).map((u) => new URL(u).host))].sort();
console.log('      asked: ' + hosts.join(' '));
check('the pages asked nobody but the deployment', hosts.length > 0 && hosts.every((h) => { const n = h.replace(/:\d+$/, ''); return n === domain || n.endsWith('.' + domain); }), hosts.join(' '));
for (const p of people) p.close();
process.exit(failed ? 1 : 0);
