#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/.."
node - <<'JS'
const fs = require('fs'), vm = require('vm'), crypto = require('crypto');
const script = fs.readFileSync('hooks/tg-approve/index.html', 'utf8')
  .match(/<script>\n([\s\S]*?)<\/script>/)[1];
function payload(expires) {
  const body = JSON.stringify({tool: 'Bash', session: 'demo', cwd: '/work', input: {command: 'make test'}}, null, 2);
  const text = `Claude Code · ${'ab'.repeat(16)}\n${body}\nDeny by default · expires 00:00:00Z`;
  return Buffer.from(`${expires}\n${text}`).toString('base64url');
}
async function run(expires) {
   const els = {heading: {textContent: 'Permission request', disabled: false, onclick: null}};
  for (const id of ['context', 'promptText', 'status', 'clock', 'allow', 'deny'])
    els[id] = {textContent: '', disabled: true, onclick: null};
  const ctx = {
    document: {getElementById: id => els[id]},
    location: {hash: '#request=' + payload(expires)},
    atob: s => Buffer.from(s, 'base64').toString('binary'),
    TextDecoder, Uint8Array, URLSearchParams, Date, Math, Number, Array, JSON, RegExp,
    crypto: {subtle: crypto.webcrypto.subtle},
    setInterval: () => 0, clearInterval: () => {},
    window: {Telegram: {WebApp: {ready() {}, sendData() {}}}},
  };
  vm.createContext(ctx);
  const body = script.replace(/review\(\)\.catch[\s\S]*$/, '');
  await vm.runInNewContext(body + '\nreview()', ctx);
  return {els};
}
(async () => {
  const huge = await run('9'.repeat(400));
  if (!huge.els.allow.disabled || huge.els.heading.textContent !== 'Permission request')
    throw new Error('overflowing expiry accepted');
  const ok = await run('9999999999');
  if (ok.els.allow.disabled || ok.els.heading.textContent !== 'Allow "Bash" once?')
    throw new Error('valid expiry rejected');
  console.log('test-tg-approve-web: PASS');
})().catch(e => { console.error(e.message); process.exit(1); });
JS
