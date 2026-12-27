-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- The web page of a challenge (mod_captcha_pow): ejabberd's page for its
-- captcha_pow, with the same words, elements and script
-- (ejabberd/patches/ejabberd/06-captcha-pow-web.patch, pow_script/0;
-- tests/component.sh holds the two scripts equal). It loads nothing, from
-- here or elsewhere: its policy lets that one script run, by its hash.
local base64 = require "prosody.util.encodings".base64;
local hashes = require "prosody.util.hashes";
local escape = require "prosody.util.stanza".xml_escape;

local script = [==[
(function () {
  'use strict';
  var K = [0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
           0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
           0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
           0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
           0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
           0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
           0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
           0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2];
  var W = new Int32Array(64);
  var IV = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];

  // One SHA-256 compression of the 64 bytes of buf at off into h.
  function block(h, buf, off) {
    var i, t1, t2, x, y;
    for (i = 0; i !== 16; i++) {
      x = off + i * 4;
      W[i] = (buf[x] << 24) | (buf[x + 1] << 16) | (buf[x + 2] << 8) | buf[x + 3];
    }
    for (i = 16; i !== 64; i++) {
      x = W[i - 15]; y = W[i - 2];
      W[i] = ((((x >>> 7) | (x << 25)) ^ ((x >>> 18) | (x << 14)) ^ (x >>> 3)) + W[i - 16] +
              (((y >>> 17) | (y << 15)) ^ ((y >>> 19) | (y << 13)) ^ (y >>> 10)) + W[i - 7]) | 0;
    }
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], k = h[7];
    for (i = 0; i !== 64; i++) {
      t1 = (k + (((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7))) +
            (g ^ (e & (f ^ g))) + K[i] + W[i]) | 0;
      t2 = ((((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10))) +
            ((a & b) | (c & (a | b)))) | 0;
      k = g; g = f; f = e; e = (d + t1) | 0; d = c; c = b; b = a; a = (t1 + t2) | 0;
    }
    h[0] = (h[0] + a) | 0; h[1] = (h[1] + b) | 0; h[2] = (h[2] + c) | 0; h[3] = (h[3] + d) | 0;
    h[4] = (h[4] + e) | 0; h[5] = (h[5] + f) | 0; h[6] = (h[6] + g) | 0; h[7] = (h[7] + k) | 0;
  }

  function hex(bytes) {
    var s = '', i;
    for (i = 0; i !== bytes.length; i++) s += (bytes[i] + 256).toString(16).slice(1);
    return s;
  }

  function start() {
    var out = document.getElementById('pow-counter');
    var box = document.getElementById('pow');
    if (!out || !box) return;
    var form = out.form;
    var status = document.getElementById('pow-status');
    var bar = document.getElementById('pow-progress');
    var text = box.getAttribute('data-prefix');
    var label = box.getAttribute('data-label').toLowerCase();
    // data-submit: 'wait', the form is sent once solved (mod_register_web's);
    // 'show', the answer is shown to be copied into the client's own field
    // and the form waits for its button (a challenge's page).
    var show = box.getAttribute('data-submit') === 'show';
    var answer = document.getElementById('pow-answer');
    var copy = document.getElementById('pow-copy');
    var send = document.getElementById('pow-send');
    var say = function (what) { status.textContent = box.getAttribute(what); };
    if (!/^[0-9a-f]{1,64}$/.test(label) || typeof TextEncoder === 'undefined') { say('data-failed'); return; }
    var prefix = new TextEncoder().encode(text);
    // The 64-byte blocks of the prefix alone are hashed once (the midstate);
    // each try hashes the rest of the prefix, the counter's digits and the padding.
    var full = prefix.length - prefix.length % 64;
    var mid = new Int32Array(IV);
    for (var o = 0; o !== full; o += 64) block(mid, prefix, o);
    var tail = prefix.subarray(full);
    var buf = new Uint8Array(128);
    var h = new Int32Array(8);
    // The label as the trailing nibbles of h[7], h[6], ...
    var words = [];
    for (var n = label.length, w = 7; n > 0; n -= 8, w--) {
      var take = Math.min(8, n);
      words.push([w, take === 8 ? -1 : (1 << (take * 4)) - 1,
                  parseInt(label.slice(n - take, n), 16) | 0]);
    }
    var expected = Math.pow(16, label.length);
    if (bar) bar.max = expected;
    var counter = 0, solved = null, wanted = false, slice = 4096;

    function tries(c) {
      var digits = String(c), len = tail.length, i, total;
      buf.fill(0);
      buf.set(tail);
      for (i = 0; i !== digits.length; i++) buf[len++] = digits.charCodeAt(i);
      buf[len] = 0x80;
      total = len + 9 > 64 ? 128 : 64;
      var bits = (full + len) * 8;
      buf[total - 4] = bits >>> 24; buf[total - 3] = bits >>> 16;
      buf[total - 2] = bits >>> 8; buf[total - 1] = bits;
      h.set(mid);
      for (i = 0; i !== total; i += 64) block(h, buf, i);
      for (i = 0; i !== words.length; i++) {
        var t = words[i];
        if ((h[t[0]] & t[1]) !== t[2]) return false;
      }
      return true;
    }

    function done(c) {
      solved = String(c);
      out.value = solved;
      if (bar) bar.value = bar.max;
      say('data-solved');
      if (show) {
        answer.value = text + solved;
        answer.hidden = false;
        copy.hidden = false;
        if (send) send.disabled = false;
        answer.focus();
        answer.select();
      } else if (wanted) {
        form.submit();
      }
    }

    // The solution is checked once more by the browser's own SHA-256 where it
    // has one (WebCrypto, in a secure context) before it is sent.
    function found(c) {
      var subtle = window.crypto && window.crypto.subtle;
      if (!subtle) { done(c); return; }
      var all = new TextEncoder().encode(text + String(c));
      subtle.digest('SHA-256', all).then(function (d) {
        var x = hex(new Uint8Array(d));
        if (x.slice(x.length - label.length) === label) done(c); else say('data-failed');
      }, function () { done(c); });
    }

    // Slices of about 50 ms, yielding through a message port (a timer is
    // slowed down in a tab in the background).
    var chan = new MessageChannel();
    chan.port1.onmessage = function () {
      var t0 = Date.now(), end = counter + slice;
      for (; counter !== end; counter++) {
        if (tries(counter)) { found(counter); return; }
      }
      var dt = Date.now() - t0;
      if (dt < 25) slice *= 2; else if (dt > 100 && slice > 1024) slice /= 2;
      if (bar) bar.value = Math.min(counter, expected * 0.99);
      chan.port2.postMessage(0);
    };
    if (copy) copy.addEventListener('click', function () {
      answer.select();
      var ok = function () { say('data-copied'); };
      if (navigator.clipboard && window.isSecureContext) {
        navigator.clipboard.writeText(answer.value).then(ok, function () {
          if (document.execCommand('copy')) ok();
        });
      } else if (document.execCommand('copy')) {
        ok();
      }
    });
    form.addEventListener('submit', function (ev) {
      if (solved === null) { ev.preventDefault(); wanted = true; say('data-wait'); }
    });
    say('data-working');
    chan.port2.postMessage(0);
  }

  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start);
  else start();
})();
]==];

local headers = {
	content_type = "text/html; charset=utf-8";
	content_security_policy = "default-src 'none'; script-src 'sha256-" .. base64.encode(hashes.sha256(script)) .. "'; "
		.. "style-src 'self' 'unsafe-inline'; img-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'";
	cache_control = "no-store";
	referrer_policy = "no-referrer";
	x_content_type_options = "nosniff";
};

local top = "<!DOCTYPE html>\n<html xmlns='http://www.w3.org/1999/xhtml' xml:lang='en' lang='en'><head>"
	.. "<meta http-equiv='Content-Type' content='text/html; charset=utf-8'/>";

local M = {};

local function answer(status, body, head)
	return { status_code = status; headers = headers; body = top .. (head or "") .. "</head><body>" .. body .. "</body></html>" };
end

M.valid = answer(200, "<p>The CAPTCHA is valid.</p>");
M.wrong = answer(401, "<h1>401 Unauthorized</h1>");
M.unknown = answer(404, "<h1>404 Not Found</h1>");

local head = "<meta name='viewport' content='width=device-width, initial-scale=1'/><title>CAPTCHA</title>";

-- The PNG of a challenge by a picture
function M.picture(png)
	return { status_code = 200; body = png; headers = { content_type = "image/png"; cache_control = "no-store"; x_content_type_options = "nosniff" } };
end
-- Its page, of BODY
function M.image(body)
	return answer(200, body, head);
end

-- CHALLENGE's page; with SEND the answer can be sent from it, not only
-- copied into the client's field
function M.challenge(challenge, send)
	return answer(200, "<div align='center'><form action='" .. challenge.id .. "' name='pow' method='POST'>"
		.. "<div id='pow' data-prefix='" .. escape(challenge.prefix) .. "' data-label='" .. challenge.label .. "' data-submit='show'"
		.. " data-working='Your browser is solving a proof of work. Keep this page open.'"
		.. " data-wait='The form is sent once the proof of work is solved.'"
		.. " data-solved='The proof of work is solved.' data-copied='The answer is copied.'"
		.. " data-failed='This browser cannot solve the proof of work.'>"
		.. "<p id='pow-status'>This page needs JavaScript to solve the proof of work.</p>"
		.. "<progress id='pow-progress'></progress>"
		.. "<p>Enter the answer in the field your client shows for this challenge"
		.. (send and ", or, if it shows none, send it from here.</p>" or ".</p>")
		.. "<input type='text' id='pow-answer' readonly='readonly' hidden='hidden' size='40' value=''/>"
		.. "<button type='button' id='pow-copy' hidden='hidden'>Copy</button>"
		.. (send and "<input type='submit' id='pow-send' disabled='disabled' value='Send'/>" or "")
		.. "<input type='hidden' name='id' value='" .. challenge.id .. "'/>"
		.. "<input type='hidden' name='counter' id='pow-counter' value=''/></div>"
		.. "<script>" .. script .. "</script></form></div>", head);
end

return M;
