/*
 * Copyright (c) 2026 Another Foundation MTÜ
 * SPDX-License-Identifier: MPL-2.0
 *
 * browser.mjs -- one person in the web client: a headless Chromium over its DevTools, for web.mjs and web-invite.mjs.
 * person(NAME, SHOTS): go(URL), run(BODY) in the page with the helpers below, shot(NAME), close().
 */
import { spawn } from 'node:child_process';
import { mkdtemp, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

export const s = JSON.stringify;
export let failed = false;
export const check = (what, ok, seen = '') => { failed ||= !ok; console.log(`${ok ? 'ok  ' : 'FAIL'}  ${what}${ok || !seen ? '' : ': ' + seen}`); };

const HELPERS = `
const all = (sel, root = document, out = []) => { out.push(...root.querySelectorAll(sel)); for (const el of root.querySelectorAll('*')) if (el.shadowRoot) all(sel, el.shadowRoot, out); return out; };
const one = (sel) => all(sel).find((e) => e.getClientRects().length) || null;
const text = () => { let o = ''; const walk = (n) => { if (n.nodeType === 3) o += n.data + ' '; else if (!['STYLE', 'SCRIPT', 'svg'].includes(n.tagName)) for (const c of (n.shadowRoot || n).childNodes) walk(c); }; walk(document.body); return o.replace(/\\s+/g, ' ').trim(); };
const nap = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (f, ms, what) => { const end = Date.now() + ms; for (;;) { const v = await f(); if (v) return v; if (Date.now() > end) throw new Error(what + ' did not come: ' + text().slice(0, 500)); await nap(200); } };
const type = (el, v) => { el.focus(); Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(el, v); el.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true })); el.dispatchEvent(new Event('change', { bubbles: true, composed: true })); };
const store = () => document.querySelector('aim-app-shell')?.store;
const open = async (jid) => { const st = store(); const row = st.state.chats.find((c) => c.jid === jid); await st.openChat(row ? row.jid : jid, st.state.activeAccount); };
const said = () => (store().state.messages || []);
`;

export async function person(name, shots) {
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
