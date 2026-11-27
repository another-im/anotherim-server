// Element Web as a real client of the rig (tests/matrix/element.sh,
// tests/megolm.sh), in the `element` container (tests/matrix/element.Dockerfile):
//
//   node element.mjs serve [PORT]     Element's static files on the loopback
//                                     (the container's command), with a
//                                     config.json naming the rig's Synapse
//   node element.mjs USER[@N] STEP... one headless Chromium under Playwright,
//                                     Element open and signed in as USER on
//                                     synapse.test, the steps in order
//
// USER is a Synapse local part (password `secret-<USER>`); @N names another
// installation of the same account (a browser profile of its own, so a new
// Matrix device: elle@2 is elle's second session). A profile lives in
// /scratch/element/USER-N and keeps Element's stores (IndexedDB: the Rust
// crypto's Olm account, sessions and room keys) across runs, as a browser
// does. The first run of a profile registers the account if needed (the
// client API, dummy auth) and signs in through Element's own login form;
// later runs find the session Element kept. Every run waits until Element's
// client has done its first sync.
//
// Each STEP is `:`-separated (the last field may hold colons); a ROOM is a
// room id (!..), an alias (#..), a name this account's steps gave a room
// (create, accept) or a room's display name.
//
//   up                     print `up user=MXID device=ID xsigning=0|1 login=form|api|kept`
//                          (session 1 signs in through the form, a later
//                          one of the same account by the client API)
//   create:NAME[:plain]    a private room, encrypted unless `plain` (the
//                          client's createRoom): `room ID`
//   invite:ROOM:MXID       `invite ok` or `invite error ...`
//   accept:SECONDS[:NAME]  the oldest pending invite, accepted with the room
//                          view's Accept button: `joined ID` (NAME, default
//                          `invited`, then names the room)
//   join:ROOM              join by id or alias (the client): `joined ID`
//   open:ROOM              the room's view, its timeline rendered: `open ID`
//   expect:ROOM:TEXT:SECONDS  wait until the room's timeline SHOWS a tile with
//                          TEXT in it: `seen body=TEXT shown=decrypted enc=megolm|plain
//                          session=SID sender=MXID shield=COLOUR`; else
//                          `timeout body=TEXT utd=N` (N tiles Element shows
//                          as "Unable to decrypt"), then `  seen: ` lines
//   lacks:ROOM:TEXT:SECONDS   wait the whole time; `lacks body=TEXT utd=N` when
//                          no tile showed TEXT, else the `seen` line
//   send:ROOM:BODY         typed into the composer, Enter: `sent event=ID
//                          enc=megolm|plain` once the server took it
//   sessions:ROOM          `session SID SENDER BODY` per decrypted message
//   state:ROOM             `state encrypted=0|1 composer="PLACEHOLDER" members=N
//                          membership=M` (Element's crypto and its composer)
//   members:ROOM           `member MXID MEMBERSHIP` each
//   rooms                  `room ID MEMBERSHIP members=N NAME` each, then the names given
//   leave:ROOM             `left ID`
//   shot:NAME              a screenshot into /shots
//   sleep:SECONDS
//
// A failing step prints its error, saves a screenshot and the page's console
// into /shots (USER-N-STEP-TIME.png/.log), and makes the exit status 1;
// the steps after it still run.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { createRequire } from 'node:module';

const PORT = Number(process.env.ELEMENT_PORT || 8080);
const HS = process.env.ELEMENT_HS || 'http://synapse.test:8008';
const SERVER = process.env.ELEMENT_SERVER || 'synapse.test';
const ROOT = process.env.ELEMENT_ROOT || '/opt/element';
const DATA = process.env.ELEMENT_DATA || '/scratch/element';
const SHOTS = process.env.ELEMENT_SHOTS || '/shots';
const BASE = `http://localhost:${PORT}`;


// ---- the static server
function serve(port) {
    const types = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript',
        '.json': 'application/json', '.wasm': 'application/wasm', '.css': 'text/css', '.svg': 'image/svg+xml',
        '.png': 'image/png', '.woff2': 'font/woff2', '.woff': 'font/woff', '.ttf': 'font/ttf',
        '.ico': 'image/x-icon', '.gif': 'image/gif', '.webp': 'image/webp', '.mp3': 'audio/mpeg', '.ogg': 'audio/ogg' };
    const config = JSON.stringify({
        default_server_config: { 'm.homeserver': { base_url: HS, server_name: SERVER } },
        disable_custom_urls: true, disable_guests: true, disable_3pid_login: true,
        brand: 'Element', default_theme: 'light', show_labs_settings: false,
        // nothing of Element's own outside the rig
        bug_report_endpoint_url: null, posthog: null, piwik: false, map_style_url: null,
        element_call: { use_exclusively: false }, jitsi: { preferred_domain: 'jitsi.invalid' },
        setting_defaults: { 'UIFeature.analytics': false, 'UIFeature.feedback': false, 'UIFeature.voip': false },
    });
    http.createServer((req, res) => {
        const url = decodeURIComponent(new URL(req.url, BASE).pathname);
        if (url === '/config.json' || /^\/config\.[^/]+\.json$/.test(url)) {
            res.writeHead(200, { 'content-type': 'application/json', 'cache-control': 'no-store' });
            return res.end(config);
        }
        let file = path.join(ROOT, path.normalize(url));
        if (!file.startsWith(ROOT)) { res.writeHead(403); return res.end(); }
        if (url === '/' || !fs.existsSync(file) || fs.statSync(file).isDirectory()) file = path.join(ROOT, 'index.html');
        res.writeHead(200, { 'content-type': types[path.extname(file)] || 'application/octet-stream' });
        fs.createReadStream(file).pipe(res);
    }).listen(port, '127.0.0.1', () => console.log(`element on ${BASE}`));
}

// ---- the driver
let page, ctx, who, prof, store, failed = false, consoleLines = [];

function out(s) { console.log(s); }
function sleep(ms) { return new Promise((r) => setTimeout(r, ms)); }
function save() { fs.writeFileSync(path.join(DATA, `${who.user}.json`), JSON.stringify(store, null, 1)); }

async function api(method, p, body, token) {
    const r = await fetch(HS + p, { method, headers: { 'content-type': 'application/json',
        ...(token ? { authorization: `Bearer ${token}` } : {}) }, body: body ? JSON.stringify(body) : undefined });
    return { status: r.status, json: await r.json().catch(() => ({})) };
}

async function main() {
    // Playwright is installed in the image (/opt/pw), not beside the driver
    const { chromium } = createRequire((process.env.PLAYWRIGHT_HOME || '/opt/pw') + '/')('playwright');
    const [spec, ...steps] = process.argv.slice(2);
    if (!spec) { out('usage: element.mjs USER[@N] STEP...'); return 2; }
    const [user, n = '1'] = spec.split('@');
    who = { user, n, mxid: `@${user}:${SERVER}`, password: `secret-${user}` };
    prof = path.join(DATA, `${user}-${n}`);
    fs.mkdirSync(prof, { recursive: true });
    fs.mkdirSync(SHOTS, { recursive: true });
    try { store = JSON.parse(fs.readFileSync(path.join(DATA, `${user}.json`), 'utf8')); } catch { store = { rooms: {}, accepted: [] }; }
    ctx = await chromium.launchPersistentContext(prof, { headless: true, viewport: { width: 1280, height: 900 },
        args: ['--no-sandbox'] });
    page = ctx.pages()[0] || await ctx.newPage();
    page.on('console', (m) => { consoleLines.push(`${m.type()} ${m.text()}`); if (consoleLines.length > 400) consoleLines.shift(); });
    page.on('pageerror', (e) => consoleLines.push(`pageerror ${e}`));
    try {
        if (!(await ready())) { failed = true; await evidence('up'); }
        else for (const s of steps) {
            const name = s.split(':')[0];
            let ok;
            try { ok = await step(s); } catch (e) { out(`${name} error ${String(e && e.message || e).split('\n')[0]}`); ok = false; }
            if (!ok) { failed = true; await evidence(name); }
        }
    } finally {
        save();
        await ctx.close().catch(() => {});
    }
    return failed ? 1 : 0;
}

async function evidence(name) {
    const base = path.join(SHOTS, `${who.user}-${who.n}-${name}-${Date.now()}`);
    await page.screenshot({ path: base + '.png', fullPage: true }).catch(() => {});
    fs.writeFileSync(base + '.log', consoleLines.join('\n') + '\n');
    out(`  evidence ${path.basename(base)}.png`);
}

// the client, from the page (Element keeps its MatrixClientPeg on window)
const CLIENT = `(() => { const p = window.mxMatrixClientPeg; const c = p && (p.get ? p.get() : p.matrixClient); return c || null; })()`;
async function inPage(fn, arg) { return page.evaluate(new Function('arg', `const c = ${CLIENT}; return (${fn})(c, arg);`), arg); }

// Element open, signed in, first sync done; signs in through the form when
// the profile has no session yet
async function ready(seconds = 180) {
    const deadline = Date.now() + seconds * 1000;
    let login = 'kept';
    if (who.n !== '1' && !fs.existsSync(path.join(prof, 'session-made'))) {
        // a further session of an account whose identity exists: Element's
        // login form would end in its "Confirm your digital identity" view,
        // which this device cannot pass without the first one's consent; a
        // session made by the client API and handed to Element (as Element's
        // own Playwright suite does) is a new, unverified device instead
        await register();
        const r = await api('POST', '/_matrix/client/v3/login', { type: 'm.login.password',
            identifier: { type: 'm.id.user', user: who.user }, password: who.password,
            initial_device_display_name: `rig ${who.user}@${who.n}` });
        if (r.status !== 200) { out(`up error login ${r.status} ${JSON.stringify(r.json)}`); return false; }
        await page.goto(BASE + '/#/login', { waitUntil: 'domcontentloaded' });
        await page.evaluate((a) => {
            localStorage.setItem('mx_hs_url', a.hs);
            localStorage.setItem('mx_user_id', a.user);
            localStorage.setItem('mx_access_token', a.token);
            localStorage.setItem('mx_device_id', a.device);
            localStorage.setItem('mx_is_guest', 'false');
            localStorage.setItem('mx_has_pickle_key', 'false');
            localStorage.setItem('mx_has_access_token', 'true');
        }, { hs: HS, user: r.json.user_id, token: r.json.access_token, device: r.json.device_id });
        fs.writeFileSync(path.join(prof, 'session-made'), r.json.device_id + '\n');
        login = 'api';
    }
    await page.goto(BASE + '/#/home', { waitUntil: 'domcontentloaded' });
    if (login === 'api') await page.reload({ waitUntil: 'domcontentloaded' });
    let reloaded = Date.now();
    while (Date.now() < deadline) {
        // a start that shows nothing for a minute (seen once: a blank page
        // after the config) is loaded again
        const st = await inPage((c) => c ? { sync: c.isInitialSyncComplete(), user: c.getUserId(), device: c.getDeviceId() } : null).catch(() => null);
        if (st) reloaded = Date.now();
        else if (Date.now() - reloaded > 60000) {
            reloaded = Date.now();
            await page.reload({ waitUntil: 'domcontentloaded' }).catch(() => {});
        }
        if (st && st.sync && await settled()) {
            const xs = await inPage(async (c) => { try { return (await c.getCrypto().getCrossSigningStatus()).publicKeysOnDevice ? 1 : 0; } catch { return 0; } });
            out(`up user=${st.user} device=${st.device} xsigning=${xs} login=${login}`);
            store.device = store.device || {};
            store.device[who.n] = st.device;
            return true;
        }
        const form = page.locator('#mx_LoginForm_username');
        if (login === 'kept' && await form.isVisible().catch(() => false) && await form.isEnabled().catch(() => false)) {
            // once: the form is disabled while Element signs in
            await register();
            try {
                await form.fill(who.user, { timeout: 5000 });
                await page.fill('#mx_LoginForm_password', who.password, { timeout: 5000 });
                await page.getByRole('button', { name: 'Sign in' }).click({ timeout: 5000 });
                login = 'form';
            } catch (e) { out(`  login retry ${String(e.message).split('\n')[0]}`); }
        } else if (/#\/welcome/.test(page.url())
                   || await page.locator('.mx_Welcome').first().isVisible().catch(() => false)) {
            // the welcome page of a profile with no session: to the form
            await page.goto(BASE + '/#/login', { waitUntil: 'domcontentloaded' });
        }
        await dismiss();
        await sleep(1000);
    }
    out('up error Element did not finish signing in and syncing');
    return false;
}

// the post-login screens a new device of an account with cross-signing gets,
// and the dialogs and toasts that would sit over the room view
async function dismiss() {
    // the session lock of this profile's previous run (its last ping is
    // recent): this run takes the session over
    if (await page.getByText('is open in another window').first().isVisible().catch(() => false)) {
        await page.getByRole('button', { name: 'Continue', exact: true }).first().click().catch(() => {});
        await sleep(500);
    }
    // (no other Continue, and no OK: those walk into the recovery key's set-up)
    for (const name of ['Skip verification for now', "I'll verify later", 'Not now', 'Later', 'Dismiss']) {
        const b = page.getByRole('button', { name, exact: true });
        if (await b.first().isVisible().catch(() => false)) { await b.first().click().catch(() => {}); await sleep(300); }
    }
    // a dialog left (the recovery key's, a new device's notice): closed
    if (await page.locator('.mx_Dialog').first().isVisible().catch(() => false)) { await page.keyboard.press('Escape'); await sleep(300); }
}
async function settled() {
    await dismiss();
    // the complete-security view (a new device) or a dialog still up
    if (await page.locator('.mx_CompleteSecurity, .mx_AuthPage').first().isVisible().catch(() => false)) return false;
    return page.locator('.mx_MatrixChat, .mx_LoggedInView').first().isVisible().catch(() => false);
}

async function register() {
    const r = await api('POST', '/_matrix/client/v3/register', { username: who.user, password: who.password,
        auth: { type: 'm.login.dummy' }, inhibit_login: true });
    if (r.status !== 200 && r.json.errcode !== 'M_USER_IN_USE') out(`register error ${r.status} ${JSON.stringify(r.json)}`);
}

async function roomId(ref) {
    if (store.rooms[ref]) return store.rooms[ref];
    const id = await inPage(async (c, ref) => {
        if (ref.startsWith('!')) return ref;
        if (ref.startsWith('#')) { try { return (await c.getRoomIdForAlias(ref)).room_id; } catch { return null; } }
        const r = c.getRooms().find((r) => r.name === ref);
        return r ? r.roomId : null;
    }, ref);
    if (!id) throw new Error(`no room ${ref}`);
    return id;
}

async function openRoom(id) {
    await page.goto(`${BASE}/#/room/${encodeURIComponent(id)}`, { waitUntil: 'domcontentloaded' });
    await dismiss();
    await page.locator('.mx_RoomView').first().waitFor({ timeout: 30000 });
}

// the tiles Element shows: event id, its text, shown as undecryptable or not
async function tiles() {
    return page.evaluate(() => [...document.querySelectorAll('.mx_RoomView [data-event-id]')].map((el) => ({
        id: el.getAttribute('data-event-id'),
        text: (el.innerText || '').replace(/\s+/g, ' ').trim(),
        utd: !!el.querySelector('.mx_DecryptionFailureBody') || /Unable to decrypt|You don't have access to this message|Waiting for this message/.test(el.innerText || ''),
    })));
}

async function describe(roomIdv, evId) {
    return inPage(async (c, a) => {
        const room = c.getRoom(a.room);
        const ev = room && room.findEventById(a.ev);
        if (!ev) return null;
        let shield = 'none';
        try { const i = await c.getCrypto().getEncryptionInfoForEvent(ev); if (i) shield = `${i.shieldColour}${i.shieldReason != null ? '/' + i.shieldReason : ''}`; } catch {}
        return { enc: ev.getWireType() === 'm.room.encrypted' ? 'megolm' : 'plain', session: ev.getWireContent().session_id || '-',
            sender: ev.getSender(), failure: ev.isDecryptionFailure() ? 1 : 0, shield };
    }, { room: roomIdv, ev: evId });
}

async function waitText(id, text, seconds, whole) {
    await openRoom(id);
    const deadline = Date.now() + seconds * 1000;
    let last = [];
    while (true) {
        last = await tiles();
        const t = last.find((t) => !t.utd && t.text.includes(text));
        if (t) {
            const d = await describe(id, t.id) || { enc: '?', session: '-', sender: '?', shield: '?' };
            return { line: `seen body=${text} shown=decrypted enc=${d.enc} session=${d.session} sender=${d.sender} shield=${d.shield} event=${t.id}`, seen: true, last };
        }
        if (Date.now() >= deadline) break;
        await sleep(whole ? 1000 : 700);
    }
    return { seen: false, last };
}

async function step(s) {
    const [cmd, ...f] = s.split(':');
    const rest = f.join(':');
    switch (cmd) {
    case 'up':
        return true;
    case 'create': {
        const [name, mode] = f;
        const id = await inPage(async (c, a) => (await c.createRoom({ name: a.name, preset: 'private_chat', visibility: 'private',
            initial_state: a.plain ? [] : [{ type: 'm.room.encryption', state_key: '', content: { algorithm: 'm.megolm.v1.aes-sha2' } }] })).room_id,
            { name, plain: mode === 'plain' });
        store.rooms[name] = id;
        out(`room ${id}`);
        return true;
    }
    case 'invite': {
        const [ref, ...m] = f;
        const id = await roomId(ref);
        const r = await inPage(async (c, a) => { try { await c.invite(a.id, a.mxid); return 'ok'; } catch (e) { return `error ${e.errcode || e.message}`; } },
            { id, mxid: m.join(':') });
        out(`invite ${r}`);
        return r === 'ok';
    }
    case 'accept': {
        const [secs, name = 'invited'] = f;
        const deadline = Date.now() + Number(secs) * 1000;
        let id = null;
        while (!id && Date.now() < deadline) {
            id = await inPage((c, done) => { const r = c.getRooms().find((r) => r.getMyMembership() === 'invite' && !done.includes(r.roomId)); return r ? r.roomId : null; }, store.accepted);
            if (!id) await sleep(1000);
        }
        if (!id) { out('timeout invite'); return false; }
        await page.goto(`${BASE}/#/room/${encodeURIComponent(id)}`, { waitUntil: 'domcontentloaded' });
        await page.getByRole('button', { name: 'Accept', exact: true }).first().click({ timeout: 30000 });
        const until = Date.now() + 60000;
        while (Date.now() < until) {
            if (await inPage((c, id) => c.getRoom(id)?.getMyMembership(), id) === 'join') break;
            await sleep(500);
        }
        store.accepted.push(id);
        store.rooms[name] = id;
        const m = await inPage((c, id) => c.getRoom(id)?.getMyMembership(), id);
        out(m === 'join' ? `joined ${id}` : `accept error membership=${m}`);
        return m === 'join';
    }
    case 'join': {
        const r = await inPage(async (c, ref) => { try { return { id: (await c.joinRoom(ref)).roomId }; } catch (e) { return { err: e.errcode || e.message }; } }, rest);
        if (r.err) { out(`join error ${r.err}`); return false; }
        store.rooms[rest] = r.id;
        out(`joined ${r.id}`);
        return true;
    }
    case 'open': {
        const id = await roomId(rest);
        await openRoom(id);
        out(`open ${id}`);
        return true;
    }
    case 'expect': case 'lacks': {
        const [ref, ...tf] = f;
        const secs = Number(tf.pop());
        const text = tf.join(':');
        const id = await roomId(ref);
        const r = await waitText(id, text, secs, cmd === 'lacks');
        const utd = r.last.filter((t) => t.utd).length;
        if (r.seen) { out(r.line); return cmd === 'expect'; }
        out(cmd === 'expect' ? `timeout body=${text} utd=${utd}` : `lacks body=${text} utd=${utd}`);
        for (const t of r.last.slice(-8)) out(`  seen: ${t.utd ? '[utd] ' : ''}${t.text.slice(0, 160)}`);
        return cmd === 'lacks';
    }
    case 'send': {
        const [ref, ...b] = f;
        const body = b.join(':');
        const id = await roomId(ref);
        await openRoom(id);
        const box = page.locator('.mx_BasicMessageComposer_input').first();
        await box.click();
        await page.keyboard.type(body);
        await page.keyboard.press('Enter');
        const deadline = Date.now() + 60000;
        while (Date.now() < deadline) {
            const ev = await inPage((c, a) => {
                const room = c.getRoom(a.id);
                const e = room && room.getLiveTimeline().getEvents().slice().reverse()
                    .find((e) => e.getSender() === c.getUserId() && e.getContent().body === a.body);
                return e ? { id: e.getId(), status: e.status, enc: e.getWireType() === 'm.room.encrypted' || e.isEncrypted() ? 'megolm' : 'plain' } : null;
            }, { id, body });
            if (ev && ev.id && ev.id.startsWith('$') && !ev.status) { out(`sent event=${ev.id} enc=${ev.enc}`); return true; }
            if (ev && ev.status === 'not_sent') { out('send error not_sent'); return false; }
            await sleep(500);
        }
        out('send error timeout');
        return false;
    }
    case 'sessions': {
        const id = await roomId(rest);
        const lines = await inPage((c, id) => c.getRoom(id).getLiveTimeline().getEvents()
            .filter((e) => e.getWireType() === 'm.room.encrypted' && !e.isDecryptionFailure())
            .map((e) => `session ${e.getWireContent().session_id} ${e.getSender()} ${e.getContent().body}`), id);
        lines.forEach(out);
        return true;
    }
    case 'state': {
        const id = await roomId(rest);
        await openRoom(id);
        const st = await inPage(async (c, id) => {
            const room = c.getRoom(id);
            let enc = 0;
            try { enc = (await c.getCrypto().isEncryptionEnabledInRoom(id)) ? 1 : 0; } catch {}
            return { enc, members: room ? room.getJoinedMemberCount() : 0, membership: room ? room.getMyMembership() : 'none' };
        }, id);
        const ph = await page.locator('.mx_BasicMessageComposer_input').first()
            .evaluate((el) => el.getAttribute('aria-label') || getComputedStyle(el).getPropertyValue('--placeholder') || '').catch(() => '');
        out(`state encrypted=${st.enc} composer="${String(ph).replace(/^'|'$/g, '').replace(/"/g, '')}" members=${st.members} membership=${st.membership}`);
        return true;
    }
    case 'members': {
        const id = await roomId(rest);
        const ms = await inPage((c, id) => c.getRoom(id).getMembers().map((m) => `member ${m.userId} ${m.membership}`), id);
        ms.forEach(out);
        return true;
    }
    case 'rooms': {
        const rs = await inPage((c) => c.getRooms().map((r) => { const ce = r.currentState.getStateEvents('m.room.create', ''); return `room ${r.roomId} ${r.getMyMembership()} members=${r.getJoinedMemberCount()} created=${ce ? new Date(ce.getTs()).toISOString() + '/' + ce.getSender() : '?'} ${r.name}`; }));
        rs.forEach(out);
        out(`names ${JSON.stringify(store.rooms)}`);
        return true;
    }
    case 'leave': {
        const id = await roomId(rest);
        await inPage((c, id) => c.leave(id), id);
        out(`left ${id}`);
        return true;
    }
    case 'shot':
        await page.screenshot({ path: path.join(SHOTS, `${who.user}-${who.n}-${rest}.png`), fullPage: true });
        out(`shot ${rest}`);
        return true;
    case 'sleep':
        await sleep(Number(rest) * 1000);
        return true;
    default:
        out(`unknown step ${cmd}`);
        return false;
    }
}

if (process.argv[2] === 'serve') serve(Number(process.argv[3] || PORT));
else main().then((rc) => process.exit(rc), (e) => { console.log(`error ${e && e.stack || e}`); process.exit(1); });
