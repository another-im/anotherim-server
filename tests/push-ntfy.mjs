// A UnifiedPush phone for tests/push-ntfy.sh, in node alone: what the ntfy app
// does (listen on a random topic with the person's account), and what a chat
// app behind it does (its keys, its token, opening what comes: RFC 8291, then
// the apush-v2 envelope).
//
//   push-ntfy.mjs new FILE BASE           the keys and the topic, into FILE; prints the token
//                                         and the envelope's public key
//   push-ntfy.mjs listen FILE BASE ws|json [USER:PASSWORD]
//                                         stays, connects again when cut, asks for
//                                         what came meanwhile; a line for each event
import { createDecipheriv, createECDH, createPrivateKey, createPublicKey, diffieHellman, generateKeyPairSync, hkdfSync, randomBytes } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import https from "node:https";

const [mode, file, base, how, account] = process.argv.slice(2);
const x25519Pub = Buffer.from("302a300506032b656e032100", "hex");

if (mode === "new") {
    const ec = createECDH("prime256v1"); ec.generateKeys();
    const seal = generateKeyPairSync("x25519");
    const letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    const phone = {
        topic: "up" + [...randomBytes(12)].map(b => letters[b % 62]).join(""),
        ec: ec.getPrivateKey("base64url"), auth: randomBytes(16).toString("base64url"),
        seal: seal.privateKey.export({ type: "pkcs8", format: "der" }).toString("base64"),
    };
    writeFileSync(file, JSON.stringify(phone));
    const e = `${base}/${phone.topic}?up=1`;
    console.log(Buffer.from(JSON.stringify({ e, k: ec.getPublicKey("base64url"), a: phone.auth, t: "ann1" })).toString("base64url"),
        seal.publicKey.export({ type: "spki", format: "der" }).subarray(-32).toString("base64"), phone.topic);
    process.exit(0);
}

const phone = JSON.parse(readFileSync(file));
const say = (...a) => console.log(...a);

function openPush(body) {       // RFC 8291, one record
    const salt = body.subarray(0, 16), idlen = body[20], as = body.subarray(21, 21 + idlen), sealed = body.subarray(21 + idlen);
    const ec = createECDH("prime256v1"); ec.setPrivateKey(Buffer.from(phone.ec, "base64url"));
    const ikm = hkdfSync("sha256", ec.computeSecret(as), Buffer.from(phone.auth, "base64url"),
        Buffer.concat([Buffer.from("WebPush: info\0"), ec.getPublicKey(), as]), 32);
    const cek = hkdfSync("sha256", ikm, salt, "Content-Encoding: aes128gcm\0", 16);
    const nonce = hkdfSync("sha256", ikm, salt, "Content-Encoding: nonce\0", 12);
    const d = createDecipheriv("aes-128-gcm", Buffer.from(cek), Buffer.from(nonce));
    d.setAuthTag(sealed.subarray(-16));
    const plain = Buffer.concat([d.update(sealed.subarray(0, -16)), d.final()]);
    return JSON.parse(plain.subarray(0, plain.lastIndexOf(2)).toString());
}
function openEnvelope(enc) {    // version 1, ephemeral key, nonce, tag, text
    const b = Buffer.from(enc, "base64"), key = createPrivateKey({ key: Buffer.from(phone.seal, "base64"), type: "pkcs8", format: "der" });
    const secret = diffieHellman({ privateKey: key, publicKey: createPublicKey({ key: Buffer.concat([x25519Pub, b.subarray(1, 33)]), type: "spki", format: "der" }) });
    const d = createDecipheriv("aes-256-gcm", Buffer.from(hkdfSync("sha256", secret, Buffer.alloc(32), "apush-v2", 32)), b.subarray(33, 45));
    d.setAAD(Buffer.from("apush-v2")); d.setAuthTag(b.subarray(45, 61));
    return Buffer.concat([d.update(b.subarray(61)), d.final()]).toString();
}

let since = "none";
function event(line) {
    if (!line.trim()) return;
    const e = JSON.parse(line);
    if (e.event === "open") return say("open");
    if (e.event !== "message") return;
    since = e.id;
    const raw = e.encoding === "base64" ? Buffer.from(e.message, "base64") : Buffer.from(e.message);
    try {
        const p = openPush(raw);
        say(`push ${raw.length} bytes kind=${p.kind} tag=${p.t} ${p.enc ? openEnvelope(p.enc) : "no envelope"}`);
    } catch (err) { say(`junk ${raw.length} bytes: ${err.message}`); }
}
const headers = account ? { Authorization: "Basic " + Buffer.from(account).toString("base64") } : {};
function connect() {
    const url = `${base}/${phone.topic}/${how}?since=${since}`;
    const again = why => { say(`closed: ${why}`); setTimeout(connect, 1000); };
    if (how === "json") {
        const r = https.get(url, { headers }, res => {
            if (res.statusCode !== 200) { res.resume(); return again(`status ${res.statusCode}`); }
            let rest = "";
            res.setEncoding("utf8");
            res.on("data", d => { const l = (rest + d).split("\n"); rest = l.pop(); l.forEach(event); });
            res.on("close", () => again("end"));
        });
        r.on("error", e => again(e.code));
    } else {
        // the handshake by hand: the global WebSocket hides the status of a refusal
        const r = https.get(url, { headers: { ...headers, Connection: "Upgrade", Upgrade: "websocket", "Sec-WebSocket-Version": "13",
            "Sec-WebSocket-Key": randomBytes(16).toString("base64") } }, res => { res.resume(); again(`status ${res.statusCode}`); });
        r.on("error", e => again(e.code));
        r.on("upgrade", (res, sock, head) => {
            let buf = Buffer.from(head), text = [];
            const send = (op, data) => {     // short frames, masked
                const m = randomBytes(4); sock.write(Buffer.concat([Buffer.from([0x80 | op, 0x80 | data.length]), m, data.map((b, i) => b ^ m[i % 4])]));
            };
            const take = () => {
                for (;;) {
                    if (buf.length < 2) return;
                    let n = buf[1] & 127, at = 2;
                    if (n === 126) { if (buf.length < 4) return; n = buf.readUInt16BE(2); at = 4; }
                    else if (n === 127) { if (buf.length < 10) return; n = Number(buf.readBigUInt64BE(2)); at = 10; }
                    if (buf.length < at + n) return;
                    const op = buf[0] & 15, fin = buf[0] & 128, data = buf.subarray(at, at + n);
                    buf = buf.subarray(at + n);
                    if (op === 9) send(10, data);
                    else if (op === 8) sock.end();
                    else if (op < 3) { text.push(data); if (fin) { event(Buffer.concat(text).toString()); text = []; } }
                }
            };
            take();
            sock.on("data", d => { buf = Buffer.concat([buf, d]); take(); });
            sock.on("error", () => {});
            sock.on("close", () => again("end"));
        });
    }
}
connect();
