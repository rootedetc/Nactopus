#!/usr/bin/env node
// Static checks for Nactopus QtQuick 2.0 / ES5 UI files and NactopusTheme.js.
'use strict';

const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert');

const ROOT = path.resolve(__dirname, '..');
const UI_DIR = path.join(ROOT, 'ui');

function walk(dir, out) {
  out = out || [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full, out);
    else if (entry.name.endsWith('.qml') || entry.name.endsWith('.js')) out.push(full);
  }
  return out;
}

function stripCommentsAndStrings(src) {
  let out = '';
  let i = 0;
  while (i < src.length) {
    const ch = src[i];
    const next = src[i + 1];
    if (ch === '/' && next === '/') {
      while (i < src.length && src[i] !== '\n') i++;
      continue;
    }
    if (ch === '/' && next === '*') {
      i += 2;
      while (i < src.length && !(src[i] === '*' && src[i + 1] === '/')) i++;
      i += 2;
      continue;
    }
    if (ch === '"' || ch === "'") {
      const quote = ch;
      i++;
      while (i < src.length) {
        if (src[i] === '\\') { i += 2; continue; }
        if (src[i] === quote) { i++; break; }
        i++;
      }
      out += '""';
      continue;
    }
    out += ch;
    i++;
  }
  return out;
}

function checkBalancedBrackets(file, clean) {
  const stack = [];
  const match = { ')': '(', '}': '{', ']': '[' };
  for (let i = 0; i < clean.length; i++) {
    const ch = clean[i];
    if (ch === '(' || ch === '{' || ch === '[') stack.push(ch);
    else if (ch === ')' || ch === '}' || ch === ']') {
      assert.strictEqual(stack.pop(), match[ch], `${file}: unbalanced '${ch}' at index ${i}`);
    }
  }
  assert.strictEqual(stack.length, 0, `${file}: unclosed brackets: ${stack.join('')}`);
}

const files = walk(UI_DIR);
assert.ok(files.length >= 6, 'Expected at least 6 UI files');

for (const file of files) {
  const rel = path.relative(ROOT, file);
  const src = fs.readFileSync(file, 'utf8');
  const clean = stripCommentsAndStrings(src);

  checkBalancedBrackets(rel, clean);

  // ES5 only checks
  assert.ok(!/\blet\s+/.test(clean), `${rel}: contains ES6 'let'`);
  assert.ok(!/\bconst\s+/.test(clean), `${rel}: contains ES6 'const'`);
  assert.ok(!/=>/.test(clean), `${rel}: contains ES6 arrow function '=>'`);
  assert.ok(!clean.includes('`'), `${rel}: contains ES6 template literal backtick`);

  if (file.endsWith('.qml')) {
    // Reject QtQuick 2.1+
    const imports = src.match(/import\s+QtQuick\s+(\d+)\.(\d+)/g) || [];
    for (const imp of imports) {
      const m = imp.match(/(\d+)\.(\d+)/);
      const major = Number(m[1]), minor = Number(m[2]);
      assert.ok(major === 2 && minor === 0, `${rel}: disallowed QtQuick version '${imp}' (must be 2.0)`);
    }

    // No .svg references in QML
    assert.ok(!/\.svg\b/i.test(src), `${rel}: contains .svg reference (use .png for NAC without QtSVG)`);

    // Check id: collisions with property/function names
    const ids = new Set();
    for (const m of src.matchAll(/\bid\s*:\s*([A-Za-z_][A-Za-z0-9_]*)/g)) {
      ids.add(m[1]);
    }
    const members = new Set();
    for (const m of src.matchAll(/\bproperty\s+(?:readonly\s+)?[A-Za-z0-9_<>.]+\s+([A-Za-z_][A-Za-z0-9_]*)/g)) {
      members.add(m[1]);
    }
    for (const m of src.matchAll(/\bfunction\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(/g)) {
      members.add(m[1]);
    }
    for (const id of ids) {
      assert.ok(!members.has(id), `${rel}: id '${id}' collides with property/function name`);
    }
  }
}

// Specific checks on ui/NactopusApp.qml
const appSrc = fs.readFileSync(path.join(UI_DIR, 'NactopusApp.qml'), 'utf8');
for (const required of ['heartbeat_ts', 'backup_available', 'pendingPackageId', 'ackTimeout',
                        'execTimeout', 'findInstalledById', 'pendingRequestId', 'daemon_alive', 'set_config', '"sync"', '"uninstall"']) {
  assert.ok(appSrc.includes(required), `ui/NactopusApp.qml missing required token: ${required}`);
}
for (const token of ['source_add', 'source_remove', 'source_enable', 'source_disable', 'selectedSourceScope', 'sourcesList']) {
  assert.ok(appSrc.includes(token), 'Missing source wiring for ' + token);
}
assert.match(appSrc, /sendRequest\("install",\s*pkg\.id,\s*undefined,\s*-1,\s*\{\s*source_id:\s*pkg\.source_id\s*\|\|\s*""/);
for (const forbidden of ['sync_catalog', 'check_updates']) {
  assert.ok(!appSrc.includes(forbidden), `ui/NactopusApp.qml contains legacy action: ${forbidden}`);
}

const component = name => fs.readFileSync(path.join(UI_DIR, 'components', name + '.qml'), 'utf8');
assert.ok(files.includes(path.join(UI_DIR, 'components', 'AddSourceSheet.qml')));
const addSheet = component('AddSourceSheet');
for (const token of ['signal submitRequested(string url)', 'https://github.com/', '1234567890', 'qwertyuiop',
                     'asdfghjkl-_', 'zxcvbnm./', '⌫', 'Clear', 'Repeater', 'MouseArea', 'Theme.px(50, sheet.u)']) {
  assert.ok(addSheet.includes(token), 'Missing keypad element ' + token);
}
const keypad = vm.createContext({ urlText: '', errorMessage: 'Failed' });
vm.runInContext(addSheet.slice(addSheet.indexOf('function enterKey'), addSheet.indexOf('Rectangle {')), keypad);
for (const key of ['github.com/', 'a', '/', 'b', 'c', '⌫', '/index.json']) keypad.enterKey(key);
assert.strictEqual(keypad.urlText, 'https://github.com/a/b/index.json');
assert.strictEqual(keypad.errorMessage, '');
keypad.enterKey('Clear');
assert.strictEqual(keypad.urlText, '');
assert.match(component('PackageDetailSheet'), /Third-party source: .*only install packages from maintainers you trust/);
assert.match(component('DynamicSettingsView'), /Slider\s*\{[^}]*enabled:\s*!view\.busy/);
for (const name of ['PackageCard', 'PackageDetailSheet']) {
  for (const token of ['OFFICIAL', 'pkg.official === false', 'pkg.source_name', 'pkg.source_id', 'warningSoft']) {
    assert.ok(component(name).includes(token), name + ' missing ' + token);
  }
  assert.match(component(name), /pkg\.quarantined/);
}
assert.ok(component('PackageDetailSheet').includes('VERIFIED OFFICIAL'), 'PackageDetailSheet missing VERIFIED OFFICIAL badge');
assert.ok(fs.readFileSync(path.join(UI_DIR, 'NactopusApp.qml'), 'utf8').includes('VERIFIED OFFICIAL'), 'NactopusApp missing VERIFIED OFFICIAL badge');

// Run the actual IPC functions against a deterministic clock and file mailbox.
let now = 100;
const timer = () => ({
  running: false, stop() { this.running = false; }, restart() { this.running = true; }
});
const writes = [];
const ipc = vm.createContext({
  Date: { now: () => now }, ackTimeout: timer(), execTimeout: timer(), quickPoll: timer(),
  settingsView: { dirty: true, draftRevision: 3 }, detailSheet: {}, addSourceSheet: {},
  installedList: [{ id: 'a' }], catalogList: [], pendingRequestId: '', lastHeartbeat: -1,
  configuringPkg: { id: 'a' }, selectedPkg: { id: 'b' },
  XMLHttpRequest: class { open() {} send(data) { writes.push(JSON.parse(data)); } }
});
ipc.app = ipc;
vm.runInContext(appSrc.slice(appSrc.indexOf('function filteredCatalog'), appSrc.indexOf('Component.onCompleted')), ipc);
const idle = { daemon_alive: true, heartbeat_ts: 1, busy: false };
assert.strictEqual(ipc.sendRequest('sync'), false);
ipc.acceptState(idle);
assert.ok(ipc.sendRequest('set_config', 'a', {}, 2));
ipc.acceptState(idle);
assert.strictEqual(ipc.sendRequest('sync'), false);
assert.strictEqual(writes.length, 1);
assert.ok(ipc.ackTimeout.running);
ipc.acceptState({ ...idle, busy: true });
assert.ok(ipc.pendingAcked && ipc.execTimeout.running && !ipc.ackTimeout.running);
ipc.acceptState({ ...idle, last_request: { id: writes[0].id, ok: true } });
assert.ok(!ipc.busyGlobal && !ipc.execTimeout.running && ipc.settingsView.dirty);
assert.strictEqual(ipc.detailSheet.statusMessage, undefined);
const failed = { ...idle, last_status: 'Failed', last_request: { id: 'other', ok: false } };
ipc.acceptState(failed);
assert.strictEqual(ipc.lastError, 'Failed');
ipc.lastError = '';
ipc.acceptState(failed);
assert.strictEqual(ipc.lastError, '');
ipc.catalogList = [
  { id: 'a', source_id: 'official', official: true, category: 'app' },
  { id: 'a', source_id: 'extra', official: false, category: 'app' },
  { id: 'b', source_id: 'extra', official: false, category: 'audio' }
];
ipc.selectedCategory = 'All';
ipc.selectedSourceScope = 'all';
assert.strictEqual(ipc.filteredCatalog().length, 3);
ipc.selectedSourceScope = 'official';
assert.strictEqual(ipc.filteredCatalog()[0], ipc.catalogList[0]);
ipc.selectedSourceScope = 'thirdparty';
ipc.selectedCategory = 'App';
assert.strictEqual(ipc.filteredCatalog().length, 1);
assert.strictEqual(ipc.filteredCatalog()[0], ipc.catalogList[1]);
ipc.selectedPkg = { id: 'a', source_id: 'extra' };
ipc.syncOpenSheets(false);
assert.strictEqual(ipc.selectedPkg, ipc.catalogList[1]);
ipc.catalogList.splice(1, 1);
ipc.syncOpenSheets(false);
assert.strictEqual(ipc.selectedPkg, null);
assert.ok(ipc.sendRequest('install', 'a', undefined, -1, { source_id: 'extra' }));
assert.strictEqual(writes[1].source_id, 'extra');
ipc.acceptState({ ...idle, last_request: { id: writes[1].id, ok: true } });
ipc.addSourceOpen = true;
for (const ok of [false, true]) {
  now++;
  const extra = { url: 'https://github.com/a/b', name: 'Example' };
  assert.ok(ipc.sendRequest('source_add', '', undefined, -1, extra));
  const sent = writes[writes.length - 1];
  assert.strictEqual(sent.url, extra.url);
  assert.strictEqual(sent.name, extra.name);
  ipc.acceptState({ ...idle, last_request: { id: sent.id, ok, error: 'Invalid index' } });
  assert.strictEqual(ipc.addSourceOpen, !ok);
  assert.strictEqual(ipc.addSourceSheet.errorMessage, ok ? '' : 'Invalid index');
}
now += 25000;
ipc.acceptState(idle);
assert.strictEqual(ipc.daemonOnline, false);
ipc.acceptState({ ...idle, heartbeat_ts: 2 });
assert.ok(ipc.daemonOnline);
for (let i = 0; i < 3; i++) ipc.pollFailed();
assert.strictEqual(ipc.daemonOnline, false);

// Load ui/NactopusTheme.js in Node vm
const themeSrc = fs.readFileSync(path.join(UI_DIR, 'NactopusTheme.js'), 'utf8')
  .replace(/^\s*\.pragma\s+library\s*$/m, '');
const ctx = vm.createContext({ Math });
vm.runInContext(themeSrc, ctx, { filename: 'NactopusTheme.js' });

assert.strictEqual(typeof ctx.px, 'function', 'NactopusTheme.px must be a function');
assert.strictEqual(typeof ctx.ambiance, 'function', 'NactopusTheme.ambiance must be a function');
assert.strictEqual(typeof ctx.categoryColor, 'function', 'NactopusTheme.categoryColor must be a function');
assert.strictEqual(typeof ctx.categoryBg, 'function', 'NactopusTheme.categoryBg must be a function');

assert.strictEqual(ctx.px(10, 1.5), 15);
assert.strictEqual(ctx.ambiance(null, 'missing_key', '#123456'), '#123456');
assert.strictEqual(ctx.ambiance({ ambiance: { foo: '#abcdef' } }, 'foo', '#000000'), '#abcdef');

for (const cat of ['app', 'interface', 'audio', 'camera', 'utility']) {
  const c = ctx.categoryColor(cat);
  const bg = ctx.categoryBg(cat);
  assert.ok(typeof c === 'string' && c.length > 0, `categoryColor(${cat}) empty`);
  assert.ok(typeof bg === 'string' && bg.length > 0, `categoryBg(${cat}) empty`);
}

console.log(`PASS: ${files.length} UI files checked, NactopusApp.qml IPC verified, NactopusTheme.js loaded.`);
