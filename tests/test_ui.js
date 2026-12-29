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
assert.ok(files.length >= 13, 'Expected at least 13 UI files');

for (const file of files) {
  const rel = path.relative(ROOT, file);
  const src = fs.readFileSync(file, 'utf8');
  const clean = stripCommentsAndStrings(src);

  checkBalancedBrackets(rel, clean);
  assert.doesNotMatch(src, /#(?:0C1016|111720|161E29|1D2735|1FB6C9|1A3945|16382E|3B2A12|3D181C|153247)/i);
  assert.doesNotMatch(clean, /\.(?:includes|startsWith|endsWith)\s*\(|Object\.assign\s*\(/);

  // ES5 only checks
  assert.ok(!/\blet\s+/.test(clean), `${rel}: contains ES6 'let'`);
  assert.ok(!/\bconst\s+/.test(clean), `${rel}: contains ES6 'const'`);
  assert.ok(!/=>/.test(clean), `${rel}: contains ES6 arrow function '=>'`);
  assert.ok(!clean.includes('`'), `${rel}: contains ES6 template literal backtick`);

  if (file.endsWith('.qml')) {
    assert.match(src, /^import QtQuick 2\.0$/m);
    assert.match(src, /^import UiKit 1\.0$/m);
    assert.doesNotMatch(clean, /\bradius\s*:/);
    assert.doesNotMatch(src, /\bsource\s*:[^\n]*https?:\/\//i);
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
                        'execTimeout', 'findInstalledById', 'pendingRequestId', 'daemon_alive', 'set_config', '"sync"', '"uninstall"',
                        'nand_minimal', 'last_ack_id', 'active_job', 'queue', 'self_update', 'update_prompt', 'media_cache',
                        'enqueueJob', 'sendQuickAction', 'update_all', 'queue_cancel', 'dismiss_update_prompt', 'fetch_media',
                        'check_self_update', 'Minimal storage use', 'SearchKeyboardSheet', 'UpdatePromptDialog']) {
  assert.ok(appSrc.includes(required), `ui/NactopusApp.qml missing required token: ${required}`);
}
for (const token of ['source_add', 'source_remove', 'source_enable', 'source_disable', 'selectedSourceScope', 'sourcesList']) {
  assert.ok(appSrc.includes(token), 'Missing source wiring for ' + token);
}
assert.match(appSrc, /enqueueJob\("install",\s*pkg\.id,\s*pkg\.source_id\s*\|\|\s*""\)/);
assert.match(appSrc, /enqueueJob\("update",\s*pkg\.id,\s*pkg\.source_id\s*\|\|\s*""\)/);
assert.match(appSrc, /enqueueJob\("uninstall",\s*pkg\.id,\s*pkg\.source_id\s*\|\|\s*""\)/);
assert.match(appSrc, /enqueueJob\("self_update",\s*"",\s*""\)/);
for (const forbidden of ['sync_catalog', 'check_updates', 'create_backup', 'Create Backup', 'BACKUP READY', 'NO BACKUP']) {
  assert.ok(!appSrc.includes(forbidden), `ui/NactopusApp.qml contains legacy token: ${forbidden}`);
}

// Verify new QML files exist
for (const newFile of [
  path.join(UI_DIR, 'UpdateNotifier.qml'),
  path.join(UI_DIR, 'components', 'UpdatePromptDialog.qml'),
  path.join(UI_DIR, 'components', 'SearchKeyboardSheet.qml')
]) {
  assert.ok(files.includes(newFile), `Missing expected UI file: ${path.relative(ROOT, newFile)}`);
}

const component = name => fs.readFileSync(path.join(UI_DIR, 'components', name + '.qml'), 'utf8');
assert.ok(files.includes(path.join(UI_DIR, 'components', 'AddSourceSheet.qml')));
for (const [name, tokens] of Object.entries({
  NacText: ['Label {', 'Text.PlainText', 'maximumLineCount: 1'],
  NacChoice: ['signal picked(int number)', 'global_toggle_color_up', 'global_button_background_color_down'],
  NacScroller: ['IconHighlightButton', 'image://icontactile/curseur', 'global_slider_line_color'],
  NacSheet: ['signal chosen(int number)', 'One moment', 'LabelButton', 'Text.PlainText'],
  DynamicSettingsView: ['ToggleSwitch', 'NacChoice', 'NacScroller'],
  PackageCard: ['IconButton', 'ToggleSwitch', 'Theme.cachedMedia'],
  PackageDetailSheet: ['BackButton', 'Theme.cachedMedia', 'Quick.Flickable']
})) {
  for (const token of tokens) assert.ok(component(name).includes(token), name + ' missing ' + token);
}
assert.match(appSrc, /property bool embedded: false/);
assert.match(appSrc, /model: app.activeTab === "store" \? app.filteredCatalogModel/);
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

// Verify SearchKeyboardSheet.enterKey behavior
const searchSheet = component('SearchKeyboardSheet');
for (const token of ['signal closeRequested()', 'signal querySubmitted(string query)', '1234567890', 'qwertyuiop', 'asdfghjkl', 'zxcvbnm', 'Space', 'Clear', 'Search', 'Text.PlainText']) {
  assert.ok(searchSheet.includes(token), 'SearchKeyboardSheet missing ' + token);
}
const searchVm = vm.createContext({ queryText: '' });
vm.runInContext(searchSheet.slice(searchSheet.indexOf('function enterKey'), searchSheet.indexOf('Rectangle {')), searchVm);
for (const key of ['a', 'u', 'd', 'i', 'o', 'Space', 'e', 'q', 'x', '\u232b']) searchVm.enterKey(key);
assert.strictEqual(searchVm.queryText, 'audio eq');
searchVm.enterKey('Clear');
assert.strictEqual(searchVm.queryText, '');

// Verify UpdatePromptDialog tokens
const promptDialog = component('UpdatePromptDialog');
for (const token of ['signal updateNowRequested()', 'signal skipRequested()', 'Skip for Now', 'Update Now', 'Text.PlainText', 'package_updates', 'self_update', 'Theme.formatChangelog']) {
  assert.ok(promptDialog.includes(token), 'UpdatePromptDialog missing ' + token);
}

// Verify PackageCard & PackageDetailSheet upgrades
const pkgCard = component('PackageCard');
for (const token of ['viewMode', 'jobState', 'jobPercent', 'jobPhase', 'mediaCache', 'deviceInfo', 'Queued', 'asynchronous: true', 'cache: false', 'Text.PlainText']) {
  assert.ok(pkgCard.includes(token), 'PackageCard missing ' + token);
}
assert.ok(!/enabled:\s*card\.mode\s*===\s*"store"\s*&&\s*!card\.busy/.test(pkgCard), 'PackageCard must stay tappable in Store mode while busy');

const detailSheet = component('PackageDetailSheet');
for (const token of ['mediaCache', 'activeJob', 'queueList', 'signal mediaRequested', 'signal cancelQueuedRequested', "What's New", 'Screenshots', 'lightbox', 'asynchronous: true', 'cache: false', 'Text.PlainText', 'VERIFIED OFFICIAL', 'QUEUED']) {
  assert.ok(detailSheet.includes(token), 'PackageDetailSheet missing ' + token);
}
assert.match(detailSheet, /installed.source_id === pkg.source_id/);
assert.match(detailSheet, /Third-party source: .*only install packages from maintainers you trust/);
assert.match(component('DynamicSettingsView'), /Slider\s*\{[^}]*enabled:\s*!view\.busy/);
for (const name of ['PackageCard', 'PackageDetailSheet']) {
  for (const token of ['OFFICIAL', 'pkg.official === false', 'pkg.source_name', 'pkg.source_id', 'color_orange']) {
    assert.ok(component(name).includes(token), name + ' missing ' + token);
  }
  assert.match(component(name), /pkg\.quarantined/);
}
assert.ok(fs.readFileSync(path.join(UI_DIR, 'NactopusApp.qml'), 'utf8').includes('VERIFIED OFFICIAL'), 'NactopusApp missing VERIFIED OFFICIAL badge');
assert.ok(appSrc.includes('filteredCatalogModel'), 'NactopusApp missing stable filteredCatalogModel');
assert.ok(appSrc.includes('onOpenChanged: if (open) queryText = app.searchQuery'), 'NactopusApp missing SearchKeyboardSheet reopen sync');

// Verify UpdateNotifier state parsing & action dispatch in Node vm
let now = 100;
const notifierSrc = fs.readFileSync(path.join(UI_DIR, 'UpdateNotifier.qml'), 'utf8');
assert.match(notifierSrc, /property bool shown: false/);
assert.match(notifierSrc, /running: notifier.shown/);
const notifierWrites = [];
let openStoreEmitted = 0;
const notifierVm = vm.createContext({
  Date: { now: () => now },
  stateData: null,
  daemonOnline: false,
  localDismissed: false,
  dismissedPromptKey: '',
  lastHeartbeat: -1,
  lastHeartbeatAt: 0,
  reqSeq: 0,
  openStoreRequested() { openStoreEmitted++; },
  XMLHttpRequest: class { open() {} send(data) { notifierWrites.push(JSON.parse(data)); } }
});
notifierVm.notifier = notifierVm;
vm.runInContext(notifierSrc.slice(notifierSrc.indexOf('function promptKey'), notifierSrc.indexOf('Component.onCompleted')), notifierVm);
const samplePrompt = {
  pending: true,
  dismissed: false,
  self_update: { available: true, version: '0.3.0', changelog: 'Speed boost' },
  package_updates: [{ id: 'cam', name: 'Camera+', from: '1.0', to: '1.2' }],
  total_count: 2
};
notifierVm.acceptState({ daemon_alive: true, heartbeat_ts: 10, update_prompt: samplePrompt });
assert.strictEqual(notifierVm.shouldShowPrompt(notifierVm.stateData), true);
notifierVm.handleSkip();
assert.strictEqual(notifierWrites[0].action, 'dismiss_update_prompt');
assert.strictEqual(openStoreEmitted, 0);
assert.strictEqual(notifierVm.shouldShowPrompt(notifierVm.stateData), false);
// Stale poll with same prompt stays hidden
notifierVm.acceptState({ daemon_alive: true, heartbeat_ts: 11, update_prompt: samplePrompt });
assert.strictEqual(notifierVm.shouldShowPrompt(notifierVm.stateData), false);
// New prompt version re-opens dialog
const newerPrompt = { ...samplePrompt, self_update: { available: true, version: '0.3.1' } };
notifierVm.acceptState({ daemon_alive: true, heartbeat_ts: 12, update_prompt: newerPrompt });
assert.strictEqual(notifierVm.shouldShowPrompt(notifierVm.stateData), true);
notifierVm.handleUpdateNow();
assert.strictEqual(notifierWrites[1].action, 'update_all');
assert.strictEqual(notifierWrites[1].include_self, true);
assert.strictEqual(openStoreEmitted, 1);
assert.strictEqual(notifierVm.shouldShowPrompt(notifierVm.stateData), false);
// Malformed state fails silently
notifierVm.acceptState(null);
notifierVm.acceptState('bad');

// Run the actual IPC functions against a deterministic clock and file mailbox.
const timer = () => ({
  running: false, stop() { this.running = false; }, restart() { this.running = true; }
});
const writes = [];
const ipc = vm.createContext({
  Date: { now: () => now }, ackTimeout: timer(), execTimeout: timer(), quickPoll: timer(),
  settingsView: { dirty: true, draftRevision: 3 }, detailSheet: {}, addSourceSheet: {},
  installedList: [{ id: 'a' }], catalogList: [], pendingRequestId: '', lastHeartbeat: -1,
  configuringPkg: { id: 'a' }, selectedPkg: { id: 'b' },
  stateData: { device: { firmware: '44.07.05.22_NAC-r0', hardware: ['wave4'] }, media_cache: {}, queue: [], active_job: null },
  searchQuery: '', compatibleOnly: false, pendingQuickId: '', quickSeq: 0, requestedIcons: {},
  wasOnline: false, filteredCatalogModel: [], lastCatalogSig: '',
  shown: true, localPromptDismissed: false,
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

// Test enqueueJob / sendQuickAction while busyGlobal is true and last_ack_id handling
ipc.busyGlobal = true;
const qBefore = writes.length;
assert.strictEqual(ipc.enqueueJob('install', 'pkg-x', 'official'), true);
assert.strictEqual(writes.length, qBefore + 1);
assert.strictEqual(writes[writes.length - 1].action, 'enqueue');
assert.strictEqual(writes[writes.length - 1].job_action, 'install');
assert.strictEqual(writes[writes.length - 1].package, 'pkg-x');
assert.strictEqual(writes[writes.length - 1].source_id, 'official');
assert.ok(ipc.pendingQuickId !== '');
ipc.acceptState({ ...idle, busy: true, last_ack_id: ipc.pendingQuickId });
assert.strictEqual(ipc.pendingQuickId, '');
assert.strictEqual(ipc.sendQuickAction('update_all', { include_self: true }), true);
assert.strictEqual(writes[writes.length - 1].action, 'update_all');
assert.strictEqual(writes[writes.length - 1].include_self, true);
ipc.busyGlobal = false;
ipc.pendingQuickId = '';

// Test updateCount() and jobForPackage()
ipc.installedList = [{ id: 'u1', update_available: true }, { id: 'u2', update_available: false }];
ipc.stateData = {
  device: { firmware: '44.07.05.22_NAC-r0', hardware: ['wave4'] },
  self_update: { available: true },
  active_job: { id: 'j1', action: 'update', package: 'u1', phase: 'downloading', percent: 45 },
  queue: [{ id: 'j2', action: 'install', package: 'pkg-q', status: 'queued' }],
  media_cache: {}
};
assert.strictEqual(ipc.updateCount(), 2);
assert.strictEqual(ipc.jobForPackage('u1').state, 'active');
assert.strictEqual(ipc.jobForPackage('u1').percent, 45);
assert.strictEqual(ipc.jobForPackage('pkg-q').state, 'queued');
assert.strictEqual(ipc.jobForPackage('none').state, '');

// Test filteredCatalog() scope, category, search, compatibleOnly, and smart sort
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

ipc.selectedSourceScope = 'all';
ipc.selectedCategory = 'All';
ipc.catalogList = [
  { id: 'ex', name: 'Demo', category: 'app', example: true },
  { id: 'badfw', name: 'OldFW', category: 'app', firmware: ['21.08.87.32_NAC-r0'] },
  { id: 'inst', name: 'InstalledOne', category: 'app', installed: true },
  { id: 'fresh', name: 'FreshApp', author: 'Marko', summary: 'Cool gauge', category: 'app' },
  { id: 'upd', name: 'Updatable', category: 'app', installed: true, update_available: true }
];
const sorted = Array.from(ipc.filteredCatalog()).map(p => p.id);
assert.deepStrictEqual(sorted, ['upd', 'fresh', 'inst', 'ex', 'badfw']);
ipc.compatibleOnly = true;
assert.deepStrictEqual(Array.from(ipc.filteredCatalog()).map(p => p.id), ['upd', 'fresh', 'inst']);
ipc.compatibleOnly = false;
ipc.searchQuery = 'gauge';
assert.deepStrictEqual(Array.from(ipc.filteredCatalog()).map(p => p.id), ['fresh']);
ipc.searchQuery = 'MARKO';
assert.deepStrictEqual(Array.from(ipc.filteredCatalog()).map(p => p.id), ['fresh']);
ipc.searchQuery = '';

// Identical snapshots retain the store model and its scroll position.
ipc.refreshCatalogModel();
const displayed = ipc.filteredCatalogModel;
ipc.catalogList = ipc.catalogList.map(pkg => ({ ...pkg }));
ipc.refreshCatalogModel();
assert.strictEqual(ipc.filteredCatalogModel, displayed);
ipc.searchQuery = 'gauge';
ipc.refreshCatalogModel();
assert.deepStrictEqual(Array.from(ipc.filteredCatalogModel, pkg => pkg.id), ['fresh']);
ipc.searchQuery = '';

// Restore original list for syncOpenSheets & source_add checks
ipc.catalogList = [
  { id: 'a', source_id: 'official', official: true, category: 'app' },
  { id: 'a', source_id: 'extra', official: false, category: 'app' },
  { id: 'b', source_id: 'extra', official: false, category: 'audio' }
];
ipc.selectedPkg = { id: 'a', source_id: 'extra' };
ipc.syncOpenSheets(false);
assert.strictEqual(ipc.selectedPkg, ipc.catalogList[1]);
ipc.catalogList.splice(1, 1);
ipc.syncOpenSheets(false);
assert.strictEqual(ipc.selectedPkg, null);
const beforeInstall = writes.length;
assert.ok(ipc.sendRequest('install', 'a', undefined, -1, { source_id: 'extra' }));
assert.strictEqual(writes[beforeInstall].source_id, 'extra');
ipc.acceptState({ ...idle, last_request: { id: writes[beforeInstall].id, ok: true } });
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

// Test fetchMissingIcons offline gating, deduplication & batch cap of 4
ipc.requestedIcons = {};
ipc.pendingQuickId = '';
ipc.catalogList = [
  { id: 'i1', icon_url: 'https://example.com/1.png' },
  { id: 'i2', icon_url: 'https://example.com/2.png' },
  { id: 'i3', icon_url: 'https://example.com/3.png' },
  { id: 'i4', icon_url: 'https://example.com/4.png' },
  { id: 'i5', icon_url: 'https://example.com/5.png' }
];
const beforeMedia = writes.length;
ipc.stateData.online = false;
ipc.fetchMissingIcons(); // skipped while offline
assert.strictEqual(writes.length, beforeMedia);
ipc.stateData.online = true;
ipc.fetchMissingIcons();
assert.strictEqual(writes.length, beforeMedia + 1);
assert.strictEqual(writes[beforeMedia].action, 'fetch_media');
assert.strictEqual(writes[beforeMedia].urls.length, 4);
ipc.fetchMissingIcons(); // blocked while pendingQuickId is set
assert.strictEqual(writes.length, beforeMedia + 1);
ipc.pendingQuickId = '';
ipc.fetchMissingIcons(); // fetches remaining 5th URL only
assert.strictEqual(writes.length, beforeMedia + 2);
assert.deepStrictEqual(Array.from(writes[beforeMedia + 1].urls), ['https://example.com/5.png']);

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
assert.strictEqual(typeof ctx.formatChangelog, 'function', 'NactopusTheme.formatChangelog must be a function');

assert.strictEqual(ctx.color({ ambiance: { foo: 'red' } }, 'foo', 'blue'), 'red');
const localImage = 'file:///tmp/nactopus/img/012345.png';
assert.strictEqual(ctx.cachedMedia({ url: localImage }, 'url'), localImage);
for (const url of ['https://example.com/image.png', 'file:///etc/passwd', 'file:///tmp/nactopus/img/../state.json']) {
  assert.strictEqual(ctx.cachedMedia({ url }, 'url'), '');
}
assert.strictEqual(ctx.px(10, 1.5), 15);
assert.strictEqual(ctx.ambiance(null, 'missing_key', '#123456'), '#123456');
assert.strictEqual(ctx.ambiance({ ambiance: { foo: '#abcdef' } }, 'foo', '#000000'), '#abcdef');

assert.strictEqual(ctx.formatChangelog(null), '');
assert.strictEqual(ctx.formatChangelog('  Fixed crash  '), 'Fixed crash');
assert.strictEqual(ctx.formatChangelog(['Added dark mode', '- Improved speed']), '- Added dark mode\n- Improved speed');
assert.strictEqual(
  ctx.formatChangelog([{ version: '1.2.0', notes: 'Faster boot' }, { version: 'v1.1.0', notes: ['Init', 'Bug fix'] }]),
  'v1.2.0: Faster boot\nv1.1.0\n- Init\n- Bug fix'
);
assert.strictEqual(ctx.formatChangelog({ version: '0.2.0', notes: 'Self-update' }), 'v0.2.0: Self-update');

for (const cat of ['app', 'interface', 'audio', 'camera', 'utility']) {
  const c = ctx.categoryColor(cat);
  const bg = ctx.categoryBg(cat);
  assert.ok(typeof c === 'string' && c.length > 0, `categoryColor(${cat}) empty`);
  assert.ok(typeof bg === 'string' && bg.length > 0, `categoryBg(${cat}) empty`);
}

console.log(`PASS: ${files.length} UI files checked, NactopusApp.qml IPC/queue/search/sort verified, UpdateNotifier & SearchKeyboardSheet verified, NactopusTheme.js loaded.`);
