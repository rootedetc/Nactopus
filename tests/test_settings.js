#!/usr/bin/env node
// Tests for SettingsView.qml, Settings wiring, and shared header divider deduplication.
'use strict';

const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert');

const ROOT = path.resolve(__dirname, '..');
const SETTINGS_PATH = path.join(ROOT, 'ui', 'components', 'SettingsView.qml');
const APP_PATH = path.join(ROOT, 'ui', 'NactopusApp.qml');
const THEME_PATH = path.join(ROOT, 'ui', 'NactopusTheme.js');

const settingsSrc = fs.readFileSync(SETTINGS_PATH, 'utf8');
const appSrc = fs.readFileSync(APP_PATH, 'utf8');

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
      const q = ch;
      i++;
      while (i < src.length) {
        if (src[i] === '\\') { i += 2; continue; }
        if (src[i] === q) { i++; break; }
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

// 1. QtQuick 2.0 / UiKit 1.0 / ES5 compliance for SettingsView.qml
const cleanSettings = stripCommentsAndStrings(settingsSrc);
assert.match(settingsSrc, /^import QtQuick 2\.0$/m);
assert.match(settingsSrc, /^import UiKit 1\.0$/m);
assert.doesNotMatch(cleanSettings, /\bradius\s*:/);
assert.doesNotMatch(cleanSettings, /\blet\s+|\bconst\s+|=>|`/);
assert.doesNotMatch(cleanSettings, /\.(?:includes|startsWith|endsWith)\s*\(|Object\.assign\s*\(/);
assert.doesNotMatch(settingsSrc, /textFormat:\s*Text\.(?:RichText|StyledText|AutoText)/);
assert.doesNotMatch(settingsSrc, /\.svg\b/i);

// 2. Section structure & honest actions (no invented or legacy controls)
for (const section of ['UPDATES & ACTIONS', 'STORAGE & CACHE', 'STATUS & SAFETY', 'SYSTEM & ABOUT']) {
  assert.ok(settingsSrc.includes(section), 'Missing Settings section: ' + section);
}
for (const signal of [
  'signal checkUpdateRequested()',
  'signal selfUpdateRequested()',
  'signal reinstallDetailsRequested()',
  'signal syncRequested()',
  'signal clearMediaRequested()',
  'signal clearQueueRequested()'
]) {
  assert.ok(settingsSrc.includes(signal), 'Missing SettingsView signal: ' + signal);
}
for (const forbidden of ['create_backup', 'Create Backup', 'sync_catalog', 'check_updates', 'BACKUP READY', 'NO BACKUP', 'Auto-Update Toggle', 'Enable Telemetry']) {
  assert.ok(!settingsSrc.includes(forbidden), 'Forbidden/inert token in SettingsView: ' + forbidden);
}

// 3. Wiring in NactopusApp.qml
assert.match(appSrc, /SettingsView\s*\{\s*id:\s*settingsPanel/);
assert.ok(appSrc.includes('visible: app.activeTab === "settings"'));
assert.ok(appSrc.includes('visible: app.activeTab !== "settings"'));
assert.ok(appSrc.includes('onCheckUpdateRequested: app.sendRequest("check_self_update", "")'));
assert.ok(appSrc.includes('onSelfUpdateRequested: app.enqueueJob("self_update", "", "")'));
assert.ok(appSrc.includes('onReinstallDetailsRequested: app.openReinstall()'));
assert.ok(appSrc.includes('onSyncRequested: app.sendRequest("sync", "")'));
assert.ok(appSrc.includes('onClearMediaRequested: app.sendQuickAction("clear_media", {})'));
assert.ok(appSrc.includes('onClearQueueRequested: app.sendQuickAction("queue_cancel", { package: "", job_id: "" })'));
assert.ok(!appSrc.includes('id: settingsDelegate'), 'Legacy flat settingsDelegate should be replaced');

// 4. Shared header duplicate top horizontal ruler fix
const headerStart = appSrc.indexOf('id: header');
assert.ok(headerStart > 0, 'Missing header item');
const statusBarStart = appSrc.indexOf('id: statusBar', headerStart);
assert.ok(statusBarStart > headerStart, 'Missing statusBar item');
const headerBlock = appSrc.slice(headerStart, statusBarStart);
assert.ok(headerBlock.includes('id: headerTabs'), 'Header NacChoice must have id: headerTabs');
assert.ok(!headerBlock.includes('global_header_bottom_line_color'), 'Duplicate full-width header bottom line must be removed');
assert.ok(headerBlock.includes('id: headerLineLeft'), 'Missing left header line segment');
assert.ok(headerBlock.includes('id: headerLineRight'), 'Missing right header line segment');
assert.ok(headerBlock.includes('y: headerTabs.height - 16 * app.u'), 'Header line segments must align with NacChoice line');
assert.ok(headerBlock.includes('visible: headerActions.width > 0'), 'Right header line must hide when headerActions is empty');
assert.ok(headerBlock.includes('x: headerTabs.x + headerTabs.width'), 'Right header line must start after headerTabs');
assert.ok(headerBlock.includes('width: headerTabs.x'), 'Left header line must end at headerTabs.x');

// 5. Evaluate SettingsView.qml helper functions
const themeSrc = fs.readFileSync(THEME_PATH, 'utf8').replace(/^\s*\.pragma\s+library\s*$/m, '');
const themeCtx = vm.createContext({});
vm.runInContext(themeSrc, themeCtx);

const fnStart = settingsSrc.indexOf('function countObjectKeys(');
const fnEnd = settingsSrc.indexOf('\n    Quick.Flickable', fnStart);
assert.ok(fnStart > 0 && fnEnd > fnStart, 'Could not extract SettingsView helper functions');

function makeView(overrides) {
  const ctx = vm.createContext({
    Theme: themeCtx,
    stateData: { nactopus_version: '0.2.1' },
    deviceInfo: { wave: 'Wave 4', firmware: '44.07.33.32', hardware: ['vp2'] },
    rescueInfo: { boot_count: 0, backup_available: false, last_backup: 'Disabled (minimal NAND)' },
    officialSource: { url: 'https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json', status: 'synced', enabled: true, last_success: 1735426162 },
    selfUpdateInfo: { current_version: '0.2.1', available: false, checked: false, error: '' },
    sourcesList: [{ id: 'official', enabled: true, official: true, url: 'https://example.com/index.json' }],
    mediaCache: {},
    activeJob: null,
    queueList: [],
    daemonOnline: true,
    isOnline: true,
    tweaksDisabled: false,
    pendingReboot: false,
    actionableSelfUpdate: false,
    reinstallRequired: false
  });
  Object.assign(ctx, overrides || {});
  ctx.view = ctx;
  vm.runInContext(settingsSrc.slice(fnStart, fnEnd), ctx);
  ctx.cachedIconCount = ctx.countObjectKeys(ctx.mediaCache);
  ctx.enabledSourceCount = ctx.countEnabledSources(ctx.sourcesList);
  ctx.totalSourceCount = (ctx.sourcesList && ctx.sourcesList.length) ? ctx.sourcesList.length : 0;
  return ctx;
}

const base = makeView();
assert.strictEqual(base.versionSummary(), 'v0.2.1  ·  Not checked yet');
assert.strictEqual(base.cacheSummary(), '0 cached icons  ·  Temporary memory (/tmp/nactopus/img)');
assert.strictEqual(base.queueSummary(), 'Idle — no queued jobs');
assert.strictEqual(base.connectionSummary(), 'Online');
assert.strictEqual(base.rescueSummary(), 'Active  ·  Boots 0');
assert.strictEqual(base.backupSummary(), 'Disabled (minimal NAND)');
assert.strictEqual(base.deviceSummary(), 'Wave 4  ·  44.07.33.32  ·  vp2');
assert.ok(base.syncSummary().indexOf('1/1 sources enabled') >= 0);

const checked = makeView({ selfUpdateInfo: { checked: true, available: false } });
assert.strictEqual(checked.versionSummary(), 'v0.2.1  ·  Up to date');

const actionable = makeView({
  actionableSelfUpdate: true,
  selfUpdateInfo: { available: true, version: '0.3.0' }
});
assert.strictEqual(actionable.versionSummary(), 'v0.2.1  ·  Update v0.3.0 available');

const reinstall = makeView({
  reinstallRequired: true,
  selfUpdateInfo: { available: true, requires_reinstall: true, version: '0.4.0' }
});
assert.strictEqual(reinstall.versionSummary(), 'v0.2.1  ·  Reinstall required for v0.4.0');

const cachedOne = makeView({
  mediaCache: { 'https://example.com/a.png': 'file:///tmp/nactopus/img/a.png', 'https://example.com/empty.png': '' }
});
assert.strictEqual(cachedOne.cachedIconCount, 1);
assert.strictEqual(cachedOne.cacheSummary(), '1 cached icon  ·  Temporary memory (/tmp/nactopus/img)');

const busyQueued = makeView({
  activeJob: { id: 'j1', action: 'install' },
  queueList: [{ id: 'j2' }, { id: 'j3' }],
  daemonOnline: true,
  isOnline: false,
  tweaksDisabled: true,
  pendingReboot: true,
  rescueInfo: { boot_count: 3, backup_available: true }
});
assert.strictEqual(busyQueued.queueSummary(), 'Active job running  ·  2 queued');
assert.strictEqual(busyQueued.connectionSummary(), 'Daemon online  ·  No network');
assert.strictEqual(busyQueued.rescueSummary(), 'Reboot pending  ·  Safe mode  ·  Boots 3');
assert.strictEqual(busyQueued.backupSummary(), 'Available');

const offline = makeView({ daemonOnline: false, isOnline: false, sourcesList: [{ id: 'a', enabled: true }, { id: 'b', enabled: false }] });
assert.strictEqual(offline.connectionSummary(), 'Daemon offline');
assert.ok(offline.syncSummary().indexOf('1/2 sources enabled') >= 0);

console.log('PASS: SettingsView.qml, Settings IPC wiring, helper logic, and header divider deduplication verified.');
