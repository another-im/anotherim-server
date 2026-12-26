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
 * but the client's own log lines below that level. A picture that went up for a draft
 * and is taken out of it goes, and the one that was sent stays. A line a check, ok or
 * FAIL; the exit code is 1 after a FAIL.
 */
import { person, check, failed, s } from './browser.mjs';

const [url, ann, annPassword, bob, bobPassword, file, shots] = process.argv.slice(2);
const domain = ann.split('@')[1];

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
const a = await person('ann', shots), b = await person('bob', shots); people.push(a, b);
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
// OLD=1: a web client before 1.5.0. It leaves such a file where it is, for a sent message could point to it. From 1.5.0 on
// a draft has a copy of its own, to which none does, and the cross takes it off the server
const old = process.env.OLD === '1';
if (inB && file) await step(old ? 'a file that went up for a draft and is taken out of it stays on the server' : 'a file taken out of a draft goes from the server, and the picture that was sent stays', async () => {
    // (what a client does ten minutes later is done here after two seconds)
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
    const sent = await a.run(`return said().find((m) => m.is_outgoing && m.content?.attachments?.some((x) => x.url)).content.attachments[0].url;`);
    const sentThere = async () => { const u = new URL(sent.replace(/^aesgcm:/, 'https:').replace(/[?#].*/, '')).href, had = a.answered('GET ' + u).length; await a.run(`await fetch(${s(u)}, { cache: 'no-store' }).catch(() => 0); return 1;`); await new Promise((r) => setTimeout(r, 300)); return a.answered('GET ' + u)[had]; };
    const cross = `all('button').find((x) => /^Remove/.test(x.getAttribute('aria-label') || x.title || '') && x.getClientRects().length)`;
    await a.run(`(await until(() => ${cross}, 5000, 'the cross')).click(); await until(() => !${cross}, 5000, 'the end of the tile'); return 1;`);
    let after = before;
    for (let i = 0; i < 15 && after === before; i++) { await new Promise((r) => setTimeout(r, 1000)); after = await there(); }
    console.log(`      the draft's file: ${before}, then ${after}: ${before !== 200 ? 'it was never there' : after === 200 ? 'it stays' : [404, 410].includes(after) ? 'deleted' : 'no clear answer'}`);
    if (before !== 200 || (old ? after !== 200 : ![404, 410].includes(after))) throw new Error(`${before}, then ${after}`);
    const kept = await sentThere();
    if (kept !== 200) throw new Error(`the picture that was sent: ${kept}, at ${sent.replace(/#.*/, '')}`);
});
const hosts = [...new Set([...a.asked, ...b.asked].filter((u) => /^(https?|wss?):/.test(u)).map((u) => new URL(u).host))].sort();
console.log('      asked: ' + hosts.join(' '));
check('the pages asked nobody but the deployment', hosts.length > 0 && hosts.every((h) => { const n = h.replace(/:\d+$/, ''); return n === domain || n.endsWith('.' + domain); }), hosts.join(' '));
for (const p of people) p.close();
process.exit(failed ? 1 : 0);
