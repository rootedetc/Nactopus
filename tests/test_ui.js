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
                     'asdfghjkl-_', 'zxcvbnm./:', '⌫', 'Clear', 'Repeater', 'MouseArea', 'Theme.px(50, sheet.u)']) {
  assert.ok(addSheet.includes(token), 'Missing keypad element ' + token);
}
assert.ok(addSheet.includes('openWithUrl'), 'AddSourceSheet must expose openWithUrl(url, autoPreview)');
const keypad = vm.createContext({ urlText: '', errorMessage: 'Failed' });
vm.runInContext(addSheet.slice(addSheet.indexOf('function enterKey'), addSheet.indexOf('Rectangle {')), keypad);
for (const key of ['github.com/', 'a', '/', 'b', 'c', '⌫', '/index.json']) keypad.enterKey(key);
assert.strictEqual(keypad.urlText, 'https://github.com/a/b/index.json');
assert.strictEqual(keypad.errorMessage, '');
keypad.enterKey('Clear');
assert.strictEqual(keypad.urlText, '');
keypad.enterKey('https://');
for (const key of ['1', '0', '.', '0', '.', '2', '.', '2', ':', '1', '8', '4', '4', '4', '/index.json']) keypad.enterKey(key);
assert.strictEqual(keypad.urlText, 'https://10.0.2.2:18444/index.json');

// DiscoverSourcesSheet.qml static interface and URL matching helpers.
const discoverSheet = component('DiscoverSourcesSheet');
for (const token of ['import QtQuick 2.0', 'import UiKit 1.0', 'property var directorySources: []',
                     'property var installedSources: []', 'property bool loading: false', 'property string errorText: ""',
                     'property bool canEdit: false', 'signal refreshRequested()',
                     'signal addSourceSelected(string url)', 'signal closeRequested()',
                     'NacText', 'NacScroller', 'LabelButton', 'BackButton', 'ADDED']) {
  assert.ok(discoverSheet.includes(token), 'DiscoverSourcesSheet missing ' + token);
}
assert.ok(discoverSheet.includes('text: "ADDED"'), 'DiscoverSourcesSheet must show an ADDED pill');
assert.ok(discoverSheet.includes('text: "Add"'), 'DiscoverSourcesSheet must show an Add button');
assert.ok(discoverSheet.includes('onClicked: sheet.addSourceSelected(sheet.itemUrl(modelData))'), 'Add must emit addSourceSelected(url)');
assert.ok(discoverSheet.includes('onClicked: sheet.refreshRequested()'), 'Refresh must emit refreshRequested()');
const discoverClean = stripCommentsAndStrings(discoverSheet);
assert.doesNotMatch(discoverClean, /\bradius\s*:/);
assert.doesNotMatch(discoverClean, /\blet\s+|\bconst\s+|=>|`/);
assert.doesNotMatch(discoverClean, /\.(?:includes|startsWith|endsWith)\s*\(|Object\.assign\s*\(/);
assert.ok(!/\.svg\b/i.test(discoverSheet));
const discoverFnStart = discoverSheet.indexOf('function trimmed(');
const discoverFnEnd = discoverSheet.indexOf('\n    Rectangle { anchors.fill', discoverFnStart);
assert.ok(discoverFnStart > 0 && discoverFnEnd > discoverFnStart, 'Could not extract DiscoverSourcesSheet helpers');
const discoverThemeSrc = fs.readFileSync(path.join(UI_DIR, 'NactopusTheme.js'), 'utf8').replace(/^\s*\.pragma\s+library\s*$/m, '');
const discoverThemeCtx = vm.createContext({});
vm.runInContext(discoverThemeSrc, discoverThemeCtx);
const discoverVm = vm.createContext({ Theme: discoverThemeCtx });
vm.runInContext(discoverSheet.slice(discoverFnStart, discoverFnEnd), discoverVm);
discoverVm.installedSources = [
  { id: 'one', url: 'https://Example.invalid/Community/index.json/' },
  { id: 'two', url: 'https://example.invalid/other.json' }
];
assert.strictEqual(discoverVm.canonicalUrl('HTTPS://Example.Invalid/Community/index.json/'), 'https://example.invalid/Community/index.json');
assert.strictEqual(discoverVm.isInstalled('https://example.invalid/Community/index.json'), true, 'Exact canonical URL should match installed source');
assert.strictEqual(discoverVm.isInstalled('https://EXAMPLE.invalid/Community/index.json/'), true, 'Case/trailing slash canonical match expected');
assert.strictEqual(discoverVm.isInstalled('https://example.invalid/missing.json'), false);
assert.strictEqual(discoverVm.isInstalled(''), false);
assert.strictEqual(discoverVm.normalizedSources(null).length, 0);
assert.strictEqual(discoverVm.normalizedSources([null, { id: 'a' }, 'bad', { id: 'b' }]).length, 2);
assert.strictEqual(discoverVm.itemUrl({ url: ' https://example.invalid/a.json ' }), 'https://example.invalid/a.json');
assert.strictEqual(discoverVm.itemUrl({ catalog_url: 'https://example.invalid/b.json' }), 'https://example.invalid/b.json');
assert.strictEqual(discoverVm.tagsLine({ tags: ['audio', 'utility'] }), 'audio  ·  utility');
assert.strictEqual(discoverVm.tagsLine({ tags: 'audio, utility' }), 'audio, utility');
assert.strictEqual(discoverVm.tagsLine({}), '');
assert.strictEqual(discoverVm.itemTitle({ name: '  Community Pack  ' }), 'Community Pack');
assert.strictEqual(discoverVm.itemTitle({ id: 'community-id' }), 'community-id');
assert.strictEqual(discoverVm.authorLine({ author: 'Marko' }), 'by Marko');
assert.strictEqual(discoverVm.descriptionLine({ description: 'Good stuff' }), 'Good stuff');

// Verify AddSourceSheet unsigned confirmation and request helpers.
const addFnStart = addSheet.indexOf('function trimValue');
const addFnEnd = addSheet.indexOf('\n    Rectangle {', addFnStart);
const addState = { confirmed: undefined, submitted: undefined, previews: [] };
const addVm = vm.createContext({
  urlText: 'owner/repo', busy: false, previewOpen: true, previewVerified: false,
  previewThirdParty: true, previewSignatureFailure: false, previewExisting: false,
  previewNeedsTrust: true, fingerprintConfirmed: false, unsignedConfirmed: false,
  previewData: { preview_token: 'tok', fingerprint: '' },
  previewFingerprint: '', pemText: '', errorMessage: '', invalidationMessage: '',
  showPem: false, daemonOnline: true,
  confirmRequested(u, t, f, p) { addState.confirmed = [u, t, f, p]; },
  submitRequested(u) { addState.submitted = u; },
  previewRequested(u, p) { addState.previews.push([u, p]); }
});
addVm.sheet = addVm;
vm.runInContext(addSheet.slice(addFnStart, addFnEnd), addVm);
assert.strictEqual(addVm.primaryText(), 'Add Source Anyway');
assert.strictEqual(addVm.statusText(), 'Not verified');
assert.match(addVm.explanationText(), /can't confirm who published this source/);
addVm.confirmPreview();
assert.strictEqual(addState.confirmed, undefined, 'unsigned confirm blocked before single confirmation');
addVm.primaryClicked();
assert.strictEqual(addVm.unsignedConfirmed, true, 'Add Source Anyway is the explicit confirmation');
assert.deepStrictEqual(Array.from(addState.confirmed), ['owner/repo', 'tok', '', '']);
addVm.previewExisting = true;
assert.strictEqual(addVm.primaryText(), 'Approve Anyway');
addVm.previewNeedsTrust = false;
assert.strictEqual(addVm.primaryText(), 'Reapprove');
addVm.previewNeedsTrust = true;
addVm.previewSignatureFailure = true;
assert.strictEqual(addVm.primaryText(), "Can't Add Source");
assert.strictEqual(addVm.statusText(), 'Verification failed');
addState.confirmed = undefined;
addVm.unsignedConfirmed = false;
addVm.confirmPreview();
addVm.primaryClicked();
assert.strictEqual(addState.confirmed, undefined, 'failed signature preview cannot be confirmed');
assert.strictEqual(addVm.unsignedConfirmed, false);
addVm.previewSignatureFailure = false;
addVm.previewVerified = true;
addVm.previewNeedsTrust = false;
addVm.fingerprintConfirmed = false;
addVm.previewData = { preview_token: 'tok', fingerprint: 'a'.repeat(64) };
addVm.previewFingerprint = 'a'.repeat(64);
assert.strictEqual(addVm.primaryText(), 'Add Source');
addState.confirmed = undefined;
addVm.confirmPreview();
assert.deepStrictEqual(Array.from(addState.confirmed), ['owner/repo', 'tok', 'a'.repeat(64), '']);
addVm.fingerprintConfirmed = true;
assert.strictEqual(addVm.primaryText(), 'Add Source');
// openWithUrl pre-fills a discovered URL and auto-triggers preview once.
addVm.pemText = 'stale';
addVm.fingerprintConfirmed = true;
addVm.unsignedConfirmed = true;
addVm.showPem = true;
addState.previews = [];
assert.strictEqual(addVm.openWithUrl('  https://10.0.2.2:18444/index.json  ', true), true);
assert.strictEqual(addVm.urlText, 'https://10.0.2.2:18444/index.json');
assert.strictEqual(addVm.fingerprintConfirmed, false);
assert.strictEqual(addVm.unsignedConfirmed, false);
assert.strictEqual(addVm.showPem, false);
assert.strictEqual(addVm.pemText, '');
assert.deepStrictEqual(Array.from(addState.previews), [['https://10.0.2.2:18444/index.json', '']]);
addState.previews = [];
assert.strictEqual(addVm.openWithUrl('https://example.invalid/feed.json', false), true);
assert.strictEqual(addState.previews.length, 0, 'openWithUrl must not preview when autoPreview is false');
addVm.busy = true;
assert.strictEqual(addVm.openWithUrl('https://example.invalid/busy.json', true), true);
assert.strictEqual(addState.previews.length, 0, 'openWithUrl must not preview while busy');
addVm.busy = false;
addVm.daemonOnline = false;
assert.strictEqual(addVm.openWithUrl('https://example.invalid/offline.json', true), true);
assert.strictEqual(addState.previews.length, 0, 'openWithUrl must not preview while daemon offline');
addVm.daemonOnline = true;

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
const dynamicSettingsSrc = component('DynamicSettingsView');
assert.match(dynamicSettingsSrc, /Slider\s*\{[^}]*enabled:\s*!view\.busy/);
// Malformed third-party entries must not crash initialization or become draft keys.
const schemaFnStart = dynamicSettingsSrc.indexOf('function schemaFields()');
const schemaFnEnd = dynamicSettingsSrc.indexOf('\n    onPkgChanged:', schemaFnStart);
const pkgChangedStart = dynamicSettingsSrc.indexOf('onPkgChanged:');
const pkgChangedBodyStart = dynamicSettingsSrc.indexOf('{', pkgChangedStart) + 1;
const pkgChangedBodyEnd = dynamicSettingsSrc.indexOf('\n    }', pkgChangedBodyStart);
const validLevel = { key: 'level', default: 5 };
const validMode = { key: 'mode', type: ' SELECT ', default: 'A', options: ['A', 'B'] };
const settingsVm = vm.createContext({
  pkg: {
    id: 'pkg',
    settings_schema: [
      null, 'invalid', {}, [], { key: 17, default: 1 },
      { key: 'numericType', type: 4, default: true },
      { key: 'nullType', type: null, default: true },
      { key: '', default: true }, { key: '   ', default: true },
      validLevel, validMode
    ],
    settings_values: { level: 7, mode: 'B' }
  },
  loadedPkgId: '', dirty: false, feedback: 'old', draftRevision: 4, draftValues: { stale: true }
});
vm.runInContext(dynamicSettingsSrc.slice(schemaFnStart, schemaFnEnd), settingsVm);
vm.runInContext('(function() {' + dynamicSettingsSrc.slice(pkgChangedBodyStart, pkgChangedBodyEnd) + '\n})()', settingsVm);
assert.strictEqual(settingsVm.schemaFields().length, 2);
assert.strictEqual(settingsVm.schemaFields()[0], validLevel);
assert.strictEqual(settingsVm.schemaFields()[1], validMode);
assert.strictEqual(settingsVm.draftValues.level, 7);
assert.strictEqual(settingsVm.draftValues.mode, 'B');
assert.strictEqual(Object.keys(settingsVm.draftValues).length, 2);
assert.strictEqual(Object.prototype.hasOwnProperty.call(settingsVm.draftValues, 'undefined'), false);
assert.strictEqual(settingsVm.draftRevision, 0);
assert.strictEqual(settingsVm.fieldType(validMode), 'select');
assert.strictEqual(settingsVm.fieldType({ type: ' RANGE ' }), 'range');
assert.strictEqual(settingsVm.fieldType({ type: 4 }), 'toggle');
assert.strictEqual(settingsVm.fieldType({}), 'toggle');
const fieldExpression = dynamicSettingsSrc.match(/property var field:\s*([^\n]+)/)[1];
const fieldVm = vm.createContext({ modelData: null });
assert.strictEqual(Object.keys(vm.runInContext(fieldExpression, fieldVm)).length, 0);
fieldVm.modelData = { key: 'level' };
assert.strictEqual(vm.runInContext(fieldExpression, fieldVm), fieldVm.modelData);
fieldVm.modelData = [];
assert.strictEqual(Object.keys(vm.runInContext(fieldExpression, fieldVm)).length, 0);
const fTypeExpression = dynamicSettingsSrc.match(/property string fType:\s*([^\n]+)/)[1];
const fTypeVm = vm.createContext({ view: { fieldType: settingsVm.fieldType }, field: { type: 'RANGE' } });
assert.strictEqual(vm.runInContext(fTypeExpression, fTypeVm), 'range');
fTypeVm.field = { type: 4 };
assert.strictEqual(vm.runInContext(fTypeExpression, fTypeVm), 'toggle');
for (const name of ['PackageCard', 'PackageDetailSheet']) {
  for (const token of ['OFFICIAL', 'pkg.official === false', 'pkg.source_name', 'pkg.source_id', 'color_orange',
                       'install_allowed', 'trusted_unsigned', 'unsigned', 'signatureFailure', 'BROWSE-ONLY']) {
    assert.ok(component(name).includes(token), name + ' missing ' + token);
  }
  assert.match(component(name), /pkg\.quarantined/);
}
assert.ok(component('PackageDetailSheet').includes('UNSIGNED'), 'PackageDetailSheet missing UNSIGNED label');
assert.ok(component('PackageCard').includes('· UNSIGNED'), 'PackageCard missing UNSIGNED origin label');
assert.ok(component('PackageDetailSheet').includes('sheet.installAllowed'), 'PackageDetailSheet install action must respect installAllowed');
assert.ok(appSrc.includes('isBuiltInOfficialId'), 'NactopusApp missing built-in official id helper');
assert.ok(appSrc.includes('isBuiltInOfficialId(id)'), 'NactopusApp missing built-in official id check');
assert.ok(appSrc.includes('id === "nactopus" || id === "official"'), 'NactopusApp must recognize both built-in official ids');
assert.ok(appSrc.includes('"Nactopus Demo Source"'), 'NactopusApp missing Nactopus Demo Source default');
assert.ok(appSrc.includes('removable: false'), 'NactopusApp main Nactopus source must be non-removable');
assert.ok(appSrc.includes('removable: true'), 'NactopusApp official showcase source must be removable');
assert.ok(appSrc.includes('repoRow.repo.removable !== false && repoRow.repo.id !== "nactopus"'), 'NactopusApp Remove action must respect non-removable nactopus');
assert.ok(appSrc.includes('trust_unsigned'), 'NactopusApp missing trust_unsigned request wiring');
assert.ok(appSrc.includes('sourceNeedsUnsignedApproval'), 'NactopusApp missing unsigned reapproval helper');
assert.ok(appSrc.includes('openSourceReapproval'), 'NactopusApp missing reapproval entry point');
assert.ok(appSrc.includes('install_allowed'), 'NactopusApp missing install_allowed policy');
assert.ok(appSrc.includes('trusted_unsigned'), 'NactopusApp missing trusted_unsigned policy');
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

// A hidden notifier must not issue polls, including when a stale timer/loader event
// calls pollState directly; becoming visible still permits the initial poll.
const pollFnStart = notifierSrc.indexOf('function pollState()');
const pollFnEnd = notifierSrc.indexOf('\n    function sendAction', pollFnStart);
const pollReads = [];
const pollVm = vm.createContext({
  shown: false,
  XMLHttpRequest: class {
    open(method, url) { this.request = { method, url }; }
    send() { pollReads.push(this.request); }
  }
});
pollVm.notifier = pollVm;
vm.runInContext(notifierSrc.slice(pollFnStart, pollFnEnd), pollVm);
pollVm.pollState();
assert.strictEqual(pollReads.length, 0);
pollVm.shown = true;
pollVm.pollState();
assert.strictEqual(pollReads.length, 1);
assert.strictEqual(pollReads[0].method, 'GET');
pollVm.shown = false;
pollVm.pollState();
assert.strictEqual(pollReads.length, 1);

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

// The Add Source flow must not use a trust toggle or key jargon.
for (const banned of ['ToggleSwitch', 'I trust this publisher', 'Use key', 'Publisher public key', 'PEM)', '"Key"', 'Unsigned"']) {
  assert.ok(!addSheet.includes(banned), 'AddSourceSheet must not show ' + banned);
}
// ---- Store row first-release checks ----
for (const [name, tokens] of Object.entries({
  PlanApprovalSheet: ['signal approveRequested()', 'signal cancelRequested()', 'signal reviewAgainRequested()', 'stepLine', 'requires_reboot', 'warnings', 'Review Again', 'Approve', 'Text.PlainText'],
  ConfirmActionSheet: ['signal confirmed()', 'signal cancelled()', 'details', 'Confirm', 'Text.PlainText'],
  ReinstallSheet: ['signal closeRequested()', 'Reinstall Required', 'instructions', 'Text.PlainText'],
  AddSourceSheet: ['signal previewRequested(string url, string pem)', 'signal confirmRequested(string url, string token, string fingerprint, string pem)',
                   'previewFingerprint', 'packages', 'previewUrl', 'previewName', 'Not verified',
                   'Advanced', 'Paste', 'TextEdit.PlainText', 'Check Source', 'Add Source Anyway',
                   'unsignedConfirmed', 'previewNeedsTrust', 'previewSignatureFailure', 'previewExisting',
                   'make changes to your system', 'Verification failed', 'Verified publisher',
                   'Reapprove', 'Add Source', "Can't Add Source"],
  UpdatePromptDialog: ['requires_reinstall !== true', 'reinstallOnlySelf']
})) {
  const src = component(name);
  for (const token of tokens) assert.ok(src.includes(token), name + ' missing ' + token);
  assert.doesNotMatch(src, /textFormat:\s*Text\.(?:RichText|StyledText|AutoText)/);
}
for (const token of ['MyApps {', 'snapshot: app.stateData', 'onCloseRequested: app.closeMyApps()',
                     'source_preview', 'source_add', 'plan_token', 'pendingPlan', 'pendingReboot',
                     'reinstall_instructions', 'ReinstallSheet', 'PlanApprovalSheet', 'ConfirmActionSheet',
                     'displaySources', 'sourceDetailLine', 'requestPlan', 'approvePlan', 'replanPending',
                     'requestSourcePreview', 'confirmSourceAdd', 'invalidatePreviewIfChanged',
                     'handleBack', 'restoreFocus', 'openDetail', 'openSearch', 'openAddSource',
                     'last_success', 'last_attempt', 'error_code', 'http_status',
                     'REBOOT REQUIRED', 'Reset Settings', 'queue_cancel']) {
  assert.ok(appSrc.includes(token), 'NactopusApp missing first-release token: ' + token);
}
assert.match(appSrc, /onInstallRequested: app\.requestPlan\("install", pkg\.id, pkg\.source_id \|\| ""\)/);
assert.match(appSrc, /onUpdateRequested: app\.requestPlan\("update", pkg\.id, pkg\.source_id \|\| ""\)/);
assert.match(appSrc, /onRemoveRequested: app\.requestPlan\("uninstall", pkg\.id, pkg\.source_id \|\| ""\)/);
assert.match(appSrc, /requestPlan\("update_all", "", ""\)/);
assert.doesNotMatch(appSrc, /onInstallRequested:\s*app\.enqueueJob/);
const cardSrc = component('PackageCard');
assert.match(cardSrc, /onStatusChanged:\s*if \(status === Image\.Error\) card\.iconFailed = true/);
assert.ok(cardSrc.includes('STALE SOURCE'));
assert.ok(cardSrc.includes('BROWSE-ONLY'));
const detailSrc = component('PackageDetailSheet');
assert.ok(detailSrc.includes('Image unavailable'));
assert.ok(detailSrc.includes('BROWSE-ONLY'));
assert.ok(detailSrc.includes('isStale'));
const settingsSrc = component('DynamicSettingsView');
assert.ok(settingsSrc.includes('resetPending'));
assert.ok(settingsSrc.includes('Approve Reset'));
assert.ok(settingsSrc.includes('settingValueValid'));
assert.ok(appSrc.includes('set_config'));
assert.ok(appSrc.includes('approve_reset'));
assert.ok(appSrc.includes('confirmation_token'));

// Theme helper checks.
assert.strictEqual(ctx.formatUtcTimestamp(null), 'Never');
assert.strictEqual(ctx.formatUtcTimestamp(0), 'Never');
assert.strictEqual(ctx.formatUtcTimestamp(''), 'Never');
assert.strictEqual(ctx.formatUtcTimestamp(1700000000), '2023-11-14 22:13 UTC');
assert.strictEqual(ctx.formatUtcTimestamp('2026-12-30T12:34:00Z'), '2026-12-30 12:34 UTC');
assert.strictEqual(ctx.formatUtcTimestamp('not-a-date'), '');
assert.strictEqual(ctx.isValidFingerprint('a'.repeat(64)), true);
assert.strictEqual(ctx.isValidFingerprint('A'.repeat(64)), false);
assert.strictEqual(ctx.isValidFingerprint('abc'), false);
assert.strictEqual(ctx.isVerifiedSource({ official: true }), false);
assert.strictEqual(ctx.isVerifiedSource({ official: true, verified: false }), false);
assert.strictEqual(ctx.isVerifiedSource({ official: true, verified: true, browse_only: true }), false);
assert.strictEqual(ctx.isVerifiedSource({ official: true, verified: true, signature_status: 'unsigned' }), false);
assert.strictEqual(ctx.isVerifiedSource({ official: false, verified: true, key_changed: true }), false);
assert.strictEqual(ctx.isVerifiedSource({ official: false, verified: true, trusted_unsigned: true }), false);
assert.strictEqual(ctx.isVerifiedSource({ official: false, verified: true, error_code: 'bad_signature' }), false);
assert.strictEqual(ctx.isVerifiedSource({ official: true, verified: true }), true);
assert.strictEqual(ctx.isInstallAllowed({ install_allowed: true, verified: false, unsigned: true }), true);
assert.strictEqual(ctx.isInstallAllowed({ install_allowed: false, verified: true }), false);
assert.strictEqual(ctx.isInstallAllowed({ trusted_unsigned: true }), true);
assert.strictEqual(ctx.isInstallAllowed({ verified: true }), true);
assert.strictEqual(ctx.isInstallAllowed({ verified: false, unsigned: true }), false);
assert.strictEqual(ctx.isInstallAllowed({ verified: false, key_changed: true, install_allowed: true }), true);
assert.strictEqual(ctx.isTrustedUnsigned({ trusted_unsigned: true, verified: false }), true);
assert.strictEqual(ctx.isTrustedUnsigned({ trusted_unsigned: true, verified: true }), false);
assert.strictEqual(ctx.sourceStatusText(null), 'Never');
assert.strictEqual(ctx.sourceStatusText({ enabled: false, stale: true }), 'Disabled');
assert.strictEqual(ctx.sourceStatusText({ stale: true }), 'Stale');
assert.strictEqual(ctx.sourceStatusText({ error_code: 'not_found' }), 'Error');
assert.strictEqual(ctx.sourceStatusText({ status: 'synced' }), 'synced');
assert.strictEqual(ctx.localIconUrl('file:///opt/nactopus/packages/demo/payload/icon.png'), 'file:///opt/nactopus/packages/demo/payload/icon.png');
for (const bad of ['', 'file:///opt/nactopus/packages/../etc/passwd', 'file:///etc/passwd',
                   'file:///opt/nactopus/packages/demo/payload/../x.png', 'https://example.com/icon.png',
                   'file:///opt/nactopus/packages/demo/payload/icon.svg']) {
  assert.strictEqual(ctx.localIconUrl(bad), '', 'localIconUrl accepted ' + bad);
}
const codeExpectations = [
  ['invalid_input', 'Invalid source address'],
  ['offline', 'Offline'],
  ['timeout', 'timed out'],
  ['tls', 'TLS'],
  ['not_found', 'nactopus.json'],
  ['rate_limited', 'Rate limited'],
  ['http', 'Server returned HTTP'],
  ['too_large', 'too large'],
  ['invalid_catalog', 'not valid Nactopus v1 JSON'],
  ['unsigned', 'browse-only'],
  ['key_changed', 'This source’s identity has changed'],
  ['bad_signature', 'Signature verification failed']
];
for (const [code, phrase] of codeExpectations) {
  const msg = ctx.describeResult({ ok: false, code, message: 'detail', data: { http_status: 500 } });
  assert.ok(msg.includes(phrase), `${code} message missing '${phrase}': ${msg}`);
  assert.ok(msg.includes('HTTP 500'), `${code} message missing HTTP status: ${msg}`);
}
const rateMsg = ctx.describeResult({ ok: false, code: 'rate_limited', data: { http_status: 429, retry_after: 60 } });
assert.ok(rateMsg.includes('HTTP 429') && rateMsg.includes('Retry after 60 seconds'));
const httpMsg = ctx.describeResult({ ok: false, code: 'http', message: 'failed', http_status: 503 });
assert.ok(httpMsg.includes('HTTP 503'));
assert.ok(!/[\u0000-\u001f]/.test(ctx.describeResult({ ok: false, code: 'offline', message: 'bad\x01\nmsg' })));
assert.strictEqual(ctx.describeResult({ ok: false, error: 'legacy failure' }), 'legacy failure');
assert.ok(ctx.describeResult({ ok: false, code: 'stale_plan', message: 'drift' }).includes('drift'));

// Notifier reinstall-only self-update exclusion.
const reinstallNotifierWrites = [];
const reinstallNotifierVm = vm.createContext({
  Date: { now: () => now },
  stateData: null, daemonOnline: false, localDismissed: false, dismissedPromptKey: '',
  lastHeartbeat: -1, lastHeartbeatAt: 0, reqSeq: 0,
  openStoreRequested() {},
  XMLHttpRequest: class { open() {} send(data) { reinstallNotifierWrites.push(JSON.parse(data)); } }
});
reinstallNotifierVm.notifier = reinstallNotifierVm;
vm.runInContext(notifierSrc.slice(notifierSrc.indexOf('function promptKey'), notifierSrc.indexOf('Component.onCompleted')), reinstallNotifierVm);
const onlyReinstall = {
  pending: true, dismissed: false,
  self_update: { available: true, version: '0.3.0', requires_reinstall: true },
  package_updates: [], total_count: 1
};
reinstallNotifierVm.acceptState({ daemon_alive: true, heartbeat_ts: 10, update_prompt: onlyReinstall });
assert.strictEqual(reinstallNotifierVm.actionableSelfUpdate(onlyReinstall), false);
assert.strictEqual(reinstallNotifierVm.promptKey(onlyReinstall), '');
assert.strictEqual(reinstallNotifierVm.shouldShowPrompt(reinstallNotifierVm.stateData), false);
const mixedPrompt = {
  pending: true, dismissed: false,
  self_update: { available: true, version: '0.3.0', requires_reinstall: true },
  package_updates: [{ id: 'cam', name: 'Camera', from: '1.0.0', to: '1.1.0' }], total_count: 2
};
reinstallNotifierVm.acceptState({ daemon_alive: true, heartbeat_ts: 11, update_prompt: mixedPrompt });
assert.strictEqual(reinstallNotifierVm.shouldShowPrompt(reinstallNotifierVm.stateData), true);
assert.strictEqual(reinstallNotifierVm.promptKey(mixedPrompt), 'cam@1.1.0');
reinstallNotifierVm.handleUpdateNow();
assert.strictEqual(reinstallNotifierWrites[0].action, 'update_all');
assert.strictEqual(reinstallNotifierWrites[0].include_self, false);

// Fresh NactopusApp VM harness for first-release flows.
const makeUiTimer = () => ({ running: false, stop() { this.running = false; }, restart() { this.running = true; } });
function makeAppVm(overrides) {
  const writes = [];
  const base = {
    Date: { now: () => 100000 },
    ackTimeout: makeUiTimer(), execTimeout: makeUiTimer(), quickPoll: makeUiTimer(),
    shown: true, modalStack: [], modalCount: 0, lastFocusTarget: 'store',
    selectedPkg: null, configuringPkg: null, addSourceOpen: false, searchSheetOpen: false,
    myAppsOpen: false, reinstallSheetOpen: false, confirmOpen: false, sourceSyncOpen: false,
    discoverOpen: false, directorySources: [], directoryLoading: false, directoryError: '',
    pollInFlight: false, pollStartedAt: 0,
    pendingPlan: null, sourcePreview: null, previewInvalidation: '', lastSourceSignature: '',
    pendingReset: null, pendingRequestId: '', pendingPackageId: '', pendingAction: '',
    pendingSettingsRev: -1, pendingAcked: false, pendingSourceId: '', pendingOperation: '',
    pendingValues: null, pendingIncludeSelf: false, requestSeq: 0, pendingQuickId: '', pendingQuickAction: '',
    quickSeq: 0, requestedIcons: {}, localPromptDismissed: false, localPendingReboot: false,
    daemonOnline: true, lastHeartbeat: -1, lastHeartbeatAt: 0, pollFailures: 0, pollSequence: 0,
    lastErrorReqId: '', lastError: '', toastMessage: '', lastCatalogSig: '', filteredCatalogModel: [],
    wasOnline: false, selectedCategory: 'All', selectedSourceScope: 'all', searchQuery: '',
    compatibleOnly: false, busyGlobal: false,
    detailSheet: {}, settingsView: { dirty: false, draftRevision: 0, feedback: '' },
    addSourceSheet: { errorMessage: '', invalidationMessage: '', urlText: '' },
    Theme: ctx,
    stateData: {
      online: true, daemon_alive: true, heartbeat_ts: 1, busy: false, busy_pkg: '',
      device: { firmware: '44.07.33.32', hardware: ['vp2'] },
      self_update: {}, update_prompt: null, media_cache: {}, catalog: [], installed: [], sources: [],
      active_job: null, queue: [], last_request: null, last_result: null
    },
    XMLHttpRequest: class {
      open(method, url) { this.method = method; this.url = url; }
      send(data) { writes.push(JSON.parse(data)); }
    }
  };
  const state = Object.assign(base, overrides || {});
  const context = vm.createContext(state);
  context.app = context;
  Object.defineProperty(context, 'catalogList', { get() { return (context.stateData && context.stateData.catalog) || []; }, configurable: true });
  Object.defineProperty(context, 'installedList', { get() { return (context.stateData && context.stateData.installed) || []; }, configurable: true });
  Object.defineProperty(context, 'sourcesList', { get() { return (context.stateData && context.stateData.sources) || []; }, configurable: true });
  vm.runInContext(appSrc.slice(appSrc.indexOf('function filteredCatalog'), appSrc.indexOf('Component.onCompleted')), context);
  context._writes = writes;
  context._state = (extra) => Object.assign({
    daemon_alive: true, heartbeat_ts: 2, busy: false, busy_pkg: '', online: true,
    device: { firmware: '44.07.33.32', hardware: ['vp2'] },
    self_update: {}, update_prompt: null, media_cache: {}, catalog: [], installed: [], sources: [],
    active_job: null, queue: [], last_request: null, last_result: null
  }, extra || {});
  return context;
}

// Reinstall-only manager release is excluded from Update All and self-update actions.
{
  const vmApp = makeAppVm();
  vmApp.stateData = Object.assign({}, vmApp.stateData, {
    self_update: { available: true, version: '0.3.0', requires_reinstall: true },
    installed: [{ id: 'p', update_available: true }]
  });
  assert.strictEqual(vmApp.canSelfUpdateInPlace(), false);
  assert.strictEqual(vmApp.updateCount(), 1);
  assert.strictEqual(vmApp.requestPlan('update_all', '', ''), true);
  assert.strictEqual(vmApp._writes[0].action, 'plan');
  assert.strictEqual(vmApp._writes[0].operation, 'update_all');
  assert.strictEqual(vmApp._writes[0].include_self, false);
  assert.strictEqual(Object.prototype.hasOwnProperty.call(vmApp._writes[0], 'pkg'), false);
  assert.strictEqual(Object.prototype.hasOwnProperty.call(vmApp._writes[0], 'source_id'), false);
  const normal = makeAppVm();
  normal.stateData = Object.assign({}, normal.stateData, {
    self_update: { available: true, version: '0.3.0', requires_reinstall: false }
  });
  assert.strictEqual(normal.canSelfUpdateInPlace(), true);
  assert.strictEqual(normal.updateCount(), 1);
  assert.strictEqual(normal.requestPlan('update_all', '', ''), true);
  assert.strictEqual(normal._writes[0].include_self, true);
  // Duplicate plan taps while a request is in flight are refused.
  assert.strictEqual(normal.requestPlan('update_all', '', ''), false);
  assert.strictEqual(normal._writes.length, 1);
  // An approved Update All with an actionable manager update queues self_update
  // separately after the package plan is applied (never for reinstall-only).
  normal.acceptState(normal._state({
    self_update: { available: true, version: '0.3.0', requires_reinstall: false },
    last_result: { id: normal._writes[0].id, ok: true, data: {
      plan_token: 'tok-ua', steps: [{ action: 'update', pkg: 'p', source_id: 'official', from_version: '1.0.0', to_version: '1.1.0', reason: 'Update' }],
      requires_reboot: false, warnings: []
    } }
  }));
  assert.strictEqual(normal.pendingPlan.include_self, true);
  assert.strictEqual(normal.pendingPlan.manager_to, '0.3.0');
  assert.strictEqual(normal.approvePlan(), true);
  const uaApply = normal._writes[1];
  assert.strictEqual(uaApply.action, 'apply_plan');
  normal.acceptState(normal._state({
    self_update: { available: true, version: '0.3.0', requires_reinstall: false },
    last_result: { id: uaApply.id, ok: true, data: {} }
  }));
  assert.strictEqual(normal._writes.length >= 3, true);
  assert.strictEqual(normal._writes[2].action, 'enqueue');
  assert.strictEqual(normal._writes[2].job_action, 'self_update');
  // Reinstall-only manager update never queues self_update from Update All.
  const reinstallOnly = makeAppVm();
  reinstallOnly.stateData = Object.assign({}, reinstallOnly.stateData, {
    self_update: { available: true, version: '0.3.0', requires_reinstall: true }
  });
  assert.strictEqual(reinstallOnly.requestPlan('update_all', '', ''), true);
  reinstallOnly.acceptState(reinstallOnly._state({
    self_update: { available: true, version: '0.3.0', requires_reinstall: true },
    last_result: { id: reinstallOnly._writes[0].id, ok: true, data: {
      plan_token: 'tok-ro', steps: [{ action: 'update', pkg: 'p', source_id: 'official', from_version: '1.0.0', to_version: '1.1.0', reason: 'Update' }],
      requires_reboot: false, warnings: []
    } }
  }));
  assert.strictEqual(reinstallOnly.pendingPlan.include_self, false);
  assert.strictEqual(reinstallOnly.approvePlan(), true);
  const roApply = reinstallOnly._writes[1];
  assert.strictEqual(reinstallOnly._writes.length, 2);
  reinstallOnly.acceptState(reinstallOnly._state({
    self_update: { available: true, version: '0.3.0', requires_reinstall: true },
    last_result: { id: roApply.id, ok: true, data: {} }
  }));
  assert.strictEqual(reinstallOnly._writes.length, 2);
  // Manager-only Update All approval skips empty apply_plan and queues self_update.
  const managerOnly = makeAppVm();
  managerOnly.stateData = Object.assign({}, managerOnly.stateData, {
    self_update: { available: true, version: '0.3.0', requires_reinstall: false }
  });
  assert.strictEqual(managerOnly.requestPlan('update_all', '', ''), true);
  managerOnly.acceptState(managerOnly._state({
    self_update: { available: true, version: '0.3.0', requires_reinstall: false },
    last_result: { id: managerOnly._writes[0].id, ok: true, data: {
      plan_token: 'tok-manager', steps: [], requires_reboot: false, warnings: []
    } }
  }));
  assert.strictEqual(managerOnly.pendingPlan.steps.length, 0);
  assert.strictEqual(managerOnly.approvePlan(), true);
  assert.strictEqual(managerOnly.pendingPlan, null);
  assert.strictEqual(managerOnly._writes.length, 2);
  assert.strictEqual(managerOnly._writes[1].action, 'enqueue');
  assert.strictEqual(managerOnly._writes[1].job_action, 'self_update');
}

// Plan request -> approval -> apply_plan -> stale_plan and blocked diagnostics.
{
  const vmApp = makeAppVm();
  assert.strictEqual(vmApp.requestPlan('install', 'hello', 'demo'), true);
  const planReq = vmApp._writes[0];
  assert.deepStrictEqual(Object.keys(planReq).sort(), ['action', 'id', 'operation', 'pkg', 'source_id'].sort());
  assert.strictEqual(planReq.action, 'plan');
  assert.strictEqual(planReq.operation, 'install');
  assert.strictEqual(planReq.pkg, 'hello');
  assert.strictEqual(planReq.source_id, 'demo');
  vmApp.acceptState(vmApp._state({
    last_result: { id: planReq.id, ok: true, code: '', message: '', data: {
      plan_token: 'tok-1',
      steps: [{ action: 'install', pkg: 'hello', source_id: 'demo', from_version: null, to_version: '1.0.0', reason: 'new install' }],
      requires_reboot: true, warnings: ['restart after install']
    } }
  }));
  assert.strictEqual(vmApp.pendingPlan.token, 'tok-1');
  assert.strictEqual(vmApp.pendingPlan.steps.length, 1);
  assert.strictEqual(vmApp.pendingPlan.requires_reboot, true);
  assert.strictEqual(vmApp.topModal(), 'plan');
  assert.strictEqual(vmApp.approvePlan(), true);
  const applyReq = vmApp._writes[1];
  assert.deepStrictEqual(Object.keys(applyReq).sort(), ['action', 'id', 'plan_token'].sort());
  assert.strictEqual(applyReq.action, 'apply_plan');
  assert.strictEqual(applyReq.plan_token, 'tok-1');
  // Duplicate approve while applying is refused.
  assert.strictEqual(vmApp.approvePlan(), false);
  vmApp.acceptState(vmApp._state({
    last_result: { id: applyReq.id, ok: true, code: '', message: '', data: { requires_reboot: true } }
  }));
  assert.strictEqual(vmApp.pendingPlan, null);
  assert.strictEqual(vmApp.topModal(), '');
  assert.strictEqual(vmApp.localPendingReboot, true);

  // Stale plan keeps the sheet open, requires review and allows replanning.
  vmApp.pendingRequestId = ''; vmApp.busyGlobal = false;
  assert.strictEqual(vmApp.requestPlan('update', 'hello', 'demo'), true);
  const planReq2 = vmApp._writes[2];
  vmApp.acceptState(vmApp._state({
    last_result: { id: planReq2.id, ok: true, data: { plan_token: 'tok-2', steps: [], requires_reboot: false, warnings: [] } }
  }));
  assert.strictEqual(vmApp.approvePlan(), true);
  const applyReq2 = vmApp._writes[3];
  vmApp.acceptState(vmApp._state({
    last_result: { id: applyReq2.id, ok: false, code: 'stale_plan', message: 'Plan changed after review', data: {} }
  }));
  assert.strictEqual(vmApp.pendingPlan.stale, true);
  assert.ok(vmApp.pendingPlan.errorMessage.includes('Plan changed'));
  assert.strictEqual(vmApp.topModal(), 'plan');
  assert.strictEqual(vmApp.approvePlan(), false);
  assert.strictEqual(vmApp.replanPending(), true);
  assert.strictEqual(vmApp._writes[4].action, 'plan');
  assert.strictEqual(vmApp._writes[4].operation, 'update');

  // Blocked plan exposes blocking package, required/available versions and remedy.
  vmApp.acceptState(vmApp._state({
    last_result: { id: vmApp._writes[4].id, ok: false, code: 'missing_version', message: 'Dependency cannot be satisfied',
                   data: { blocking_id: 'base', required: '>=2.0.0,<3.0.0', available: ['1.2.0', '1.9.9'], remedy: 'Publish base 2.x' } }
  }));
  assert.strictEqual(vmApp.pendingPlan.blocked, true);
  assert.ok(vmApp.pendingPlan.detailsText.includes('base'));
  assert.ok(vmApp.pendingPlan.detailsText.includes('>=2.0.0,<3.0.0'));
  assert.ok(vmApp.pendingPlan.detailsText.includes('1.2.0'));
  assert.ok(vmApp.pendingPlan.detailsText.includes('Publish base 2.x'));
  assert.strictEqual(vmApp.approvePlan(), false);
}

// Source preview, manual PEM provisioning, confirmation, errors and invalidation.
{
  const vmApp = makeAppVm({ addSourceOpen: true });
  vmApp.stateData = Object.assign({}, vmApp.stateData, {
    sources: [{ id: 'official', name: 'Official', url: 'https://example.invalid/nactopus.json', official: true,
                enabled: true, verified: true, status: 'synced', stale: false, package_count: 1,
                last_success: 1700000000, last_attempt: 1700000100, fingerprint: 'b'.repeat(64) }],
    catalog: [{ id: 'demo', source_id: 'official', version: '1.0.0', sha256: 'c'.repeat(64) }]
  });
  assert.strictEqual(vmApp.requestSourcePreview('owner/repo', ''), true);
  const prevReq = vmApp._writes[0];
  assert.deepStrictEqual(Object.keys(prevReq).sort(), ['action', 'id', 'url'].sort());
  assert.strictEqual(prevReq.action, 'source_preview');
  assert.strictEqual(prevReq.url, 'owner/repo');
  vmApp.acceptState(vmApp._state({
    last_result: { id: prevReq.id, ok: true, data: {
      preview_token: 'ptok', url: 'https://github.com/owner/repo/releases/latest/download/nactopus.json',
      name: 'Publisher', count: 3, fingerprint: 'a'.repeat(64), verified: true
    } }
  }));
  assert.strictEqual(vmApp.sourcePreview.preview_token, 'ptok');
  assert.strictEqual(vmApp.sourcePreview.count, 3);
  assert.strictEqual(vmApp.confirmSourceAdd('owner/repo', 'ptok', 'a'.repeat(64), ''), true);
  const addReq = vmApp._writes[1];
  assert.strictEqual(addReq.action, 'source_add');
  assert.strictEqual(addReq.url, 'owner/repo');
  assert.strictEqual(addReq.preview_token, 'ptok');
  assert.strictEqual(addReq.fingerprint, 'a'.repeat(64));
  assert.strictEqual(Object.prototype.hasOwnProperty.call(addReq, 'package'), false);
  assert.strictEqual(Object.prototype.hasOwnProperty.call(addReq, 'pem'), false);
  // Key change error is surfaced with HTTP status and invalidates the preview.
  vmApp.acceptState(vmApp._state({
    last_result: { id: addReq.id, ok: false, code: 'key_changed', message: 'new key', data: { http_status: 409 } }
  }));
  assert.ok(vmApp.addSourceSheet.errorMessage.includes('identity has changed'));
  assert.ok(vmApp.addSourceSheet.errorMessage.includes('HTTP 409'));
  assert.strictEqual(vmApp.sourcePreview, null);
  assert.strictEqual(vmApp.addSourceOpen, true);

  // Unsigned third-party preview confirm sends preview_token + trust_unsigned:true
  // (including reapproval of an existing unsigned feed) and never a fingerprint.
  vmApp.pendingRequestId = ''; vmApp.busyGlobal = false;
  assert.strictEqual(vmApp.requestSourcePreview('owner/legacy', ''), true);
  const legacyPrev = vmApp._writes[vmApp._writes.length - 1];
  vmApp.acceptState(vmApp._state({
    last_result: { id: legacyPrev.id, ok: true, data: {
      preview_token: 'legacy-tok', url: 'https://example.invalid/legacy/nactopus.json',
      name: 'Legacy', count: 1, fingerprint: null, verified: false, unsigned: true,
      official: false, install_allowed: false, trusted_unsigned: false, existing: true
    } }
  }));
  assert.strictEqual(vmApp.sourcePreview.verified, false);
  assert.strictEqual(vmApp.confirmSourceAdd('owner/legacy', 'legacy-tok', '', ''), true);
  const legacyAdd = vmApp._writes[vmApp._writes.length - 1];
  assert.strictEqual(legacyAdd.action, 'source_add');
  assert.strictEqual(legacyAdd.url, 'owner/legacy');
  assert.strictEqual(legacyAdd.preview_token, 'legacy-tok');
  assert.strictEqual(legacyAdd.trust_unsigned, true);
  assert.strictEqual(Object.prototype.hasOwnProperty.call(legacyAdd, 'fingerprint'), false);
  assert.strictEqual(Object.prototype.hasOwnProperty.call(legacyAdd, 'pem'), false);
  vmApp.acceptState(vmApp._state({
    last_result: { id: legacyAdd.id, ok: true, data: { trusted_unsigned: true, install_allowed: true } }
  }));
  assert.strictEqual(vmApp.sourcePreview, null);
  assert.strictEqual(vmApp.addSourceOpen, false);

  // Legacy direct callers with no preview token still use source-add without approval fields.
  vmApp.pendingRequestId = ''; vmApp.busyGlobal = false;
  assert.strictEqual(vmApp.confirmSourceAdd('https://github.com/old/repo', '', '', ''), true);
  const legacyDirect = vmApp._writes[vmApp._writes.length - 1];
  assert.strictEqual(legacyDirect.action, 'source_add');
  assert.strictEqual(Object.prototype.hasOwnProperty.call(legacyDirect, 'preview_token'), false);
  assert.strictEqual(Object.prototype.hasOwnProperty.call(legacyDirect, 'trust_unsigned'), false);
  vmApp.acceptState(vmApp._state({ last_result: { id: legacyDirect.id, ok: true, data: {} } }));
  vmApp.addSourceOpen = true;

  // Signature/key failure previews are blocked and cannot be trusted unsigned.
  vmApp.pendingRequestId = ''; vmApp.busyGlobal = false;
  assert.strictEqual(vmApp.requestSourcePreview('owner/rotated', ''), true);
  const failedPrev = vmApp._writes[vmApp._writes.length - 1];
  vmApp.acceptState(vmApp._state({
    last_result: { id: failedPrev.id, ok: true, data: {
      preview_token: 'failed-tok', url: 'https://example.invalid/rotated/nactopus.json',
      name: 'Rotated', count: 1, fingerprint: 'f'.repeat(64), verified: false, key_changed: true
    } }
  }));
  assert.strictEqual(vmApp.confirmSourceAdd('owner/rotated', 'failed-tok', '', ''), false);

  // Manual PEM is included only when provided.
  vmApp.pendingRequestId = ''; vmApp.busyGlobal = false;
  assert.strictEqual(vmApp.requestSourcePreview('owner/repo', '  -----BEGIN PUBLIC KEY-----\nKEY\n-----END PUBLIC KEY-----\n'), true);
  const pemReq = vmApp._writes[vmApp._writes.length - 1];
  assert.ok(pemReq.pem.startsWith('-----BEGIN PUBLIC KEY-----'));
  assert.ok(pemReq.pem.endsWith('-----END PUBLIC KEY-----'));
  vmApp.acceptState(vmApp._state({
    last_result: { id: pemReq.id, ok: true, data: {
      preview_token: 'ptok2', url: 'https://github.com/owner/repo/releases/latest/download/nactopus.json',
      name: 'Publisher', count: 3, fingerprint: 'd'.repeat(64), verified: true
    } }
  }));
  assert.strictEqual(vmApp.confirmSourceAdd('owner/repo', 'ptok2', 'd'.repeat(64), pemReq.pem), true);
  const pemAdd = vmApp._writes[vmApp._writes.length - 1];
  assert.ok(pemAdd.pem.startsWith('-----BEGIN PUBLIC KEY-----'));
  vmApp.acceptState(vmApp._state({
    last_result: { id: pemAdd.id, ok: true, data: {} }
  }));
  assert.strictEqual(vmApp.sourcePreview, null);
  assert.strictEqual(vmApp.addSourceOpen, false);

  // Preview invalidation on catalog or pin change.
  vmApp.pendingRequestId = ''; vmApp.busyGlobal = false;
  assert.strictEqual(vmApp.requestSourcePreview('owner/repo', ''), true);
  const prev3 = vmApp._writes[vmApp._writes.length - 1];
  vmApp.acceptState(vmApp._state({
    last_result: { id: prev3.id, ok: true, data: { preview_token: 'ptok3', url: 'https://example.invalid/x', name: 'X', count: 1, fingerprint: '', verified: false } }
  }));
  assert.ok(vmApp.sourcePreview);
  vmApp.acceptState(vmApp._state({
    sources: [{ id: 'official', name: 'Official', url: 'https://example.invalid/nactopus.json', official: true,
                enabled: true, verified: true, status: 'synced', stale: false, package_count: 1,
                last_success: 1700000000, last_attempt: 1700000100, fingerprint: 'e'.repeat(64) }],
    catalog: vmApp.stateData.catalog
  }));
  assert.strictEqual(vmApp.sourcePreview, null);
  assert.ok(vmApp.previewInvalidation.includes('Catalog or key changed'));
  assert.ok(vmApp.addSourceSheet.invalidationMessage.includes('Catalog or key changed'));

  // Preview invalidation also catches install_allowed/trusted_unsigned changes.
  vmApp.pendingRequestId = ''; vmApp.busyGlobal = false;
  assert.strictEqual(vmApp.requestSourcePreview('owner/trust', ''), true);
  const prev4 = vmApp._writes[vmApp._writes.length - 1];
  vmApp.acceptState(vmApp._state({
    sources: [{ id: 'unsigned_pending', name: 'Unsigned', url: 'https://example.invalid/pending.json', official: false,
                enabled: true, verified: false, unsigned: true, trusted_unsigned: false, install_allowed: false,
                status: 'synced', stale: false, package_count: 1 }],
    last_result: { id: prev4.id, ok: true, data: {
      preview_token: 'ptok4', url: 'https://example.invalid/pending.json', name: 'Unsigned', count: 1,
      fingerprint: null, verified: false, unsigned: true, trusted_unsigned: false, install_allowed: false, existing: true
    } }
  }));
  assert.ok(vmApp.sourcePreview);
  vmApp.acceptState(vmApp._state({
    sources: [{ id: 'unsigned_pending', name: 'Unsigned', url: 'https://example.invalid/pending.json', official: false,
                enabled: true, verified: false, unsigned: true, trusted_unsigned: true, install_allowed: true,
                status: 'synced', stale: false, package_count: 1 }],
    catalog: vmApp.stateData.catalog
  }));
  assert.strictEqual(vmApp.sourcePreview, null);
  assert.ok(vmApp.addSourceSheet.invalidationMessage.includes('Catalog or key changed'));

  // Preview error reports not_found advice and retry guidance.
  vmApp.pendingRequestId = ''; vmApp.busyGlobal = false;
  assert.strictEqual(vmApp.requestSourcePreview('owner/missing', ''), true);
  const missingReq = vmApp._writes[vmApp._writes.length - 1];
  vmApp.acceptState(vmApp._state({
    last_result: { id: missingReq.id, ok: false, code: 'not_found', message: 'no asset', data: { http_status: 404 } }
  }));
  assert.ok(vmApp.addSourceSheet.errorMessage.includes('nactopus.json'));
  assert.ok(vmApp.addSourceSheet.errorMessage.includes('HTTP 404'));

  // Bundled official sources are offered even with an empty source list and are
  // usable without keys through install_allowed while staying unsigned.
  const emptyApp = makeAppVm();
  const emptySources = emptyApp.buildDisplaySources();
  assert.strictEqual(emptySources.length, 2);
  assert.strictEqual(emptySources[0].id, 'nactopus');
  assert.strictEqual(emptySources[0].removable, false);
  assert.strictEqual(emptySources[0].install_allowed, true);
  assert.strictEqual(emptySources[1].id, 'official');
  assert.strictEqual(emptySources[1].removable, true);
  assert.strictEqual(emptySources[1].install_allowed, true);
  assert.strictEqual(emptyApp.findOfficialSource().id, 'nactopus');
  // Both genuine bundled official rows keep the octopus badge while staying unsigned.
  assert.strictEqual(emptyApp.sourceBadgeKind(emptySources[0], emptySources), 'official');
  assert.strictEqual(emptyApp.sourceBadgeKind(emptySources[1], emptySources), 'official');
  assert.strictEqual(emptyApp.sourceVerified(emptySources[0]), false);
  assert.strictEqual(emptyApp.sourceVerified(emptySources[1]), false);
  // Source rows are browse-only unless verified, never inferred from official flag.
  assert.strictEqual(emptyApp.sourceVerified({ official: true, verified: false }), false);
  assert.strictEqual(emptyApp.sourceVerified({ official: true, verified: true }), true);
  assert.strictEqual(emptyApp.sourceVerified({ official: false, verified: true, trusted_unsigned: true }), false);
  // Explicit daemon booleans are respected for install policy.
  assert.strictEqual(emptyApp.sourceInstallAllowed({ install_allowed: true, verified: false, trusted_unsigned: true, unsigned: true }), true);
  assert.strictEqual(emptyApp.sourceInstallAllowed({ install_allowed: false, verified: true }), false);
  assert.strictEqual(emptyApp.sourceInstallAllowed({ install_allowed: false, trusted_unsigned: true }), false);
  assert.strictEqual(emptyApp.sourceInstallAllowed({ trusted_unsigned: true, verified: false }), true);

  // Existing unsigned third-party feeds can be reapproved through preview.
  const reapproveApp = makeAppVm({
    addSourceOpen: false,
    addSourceSheet: { errorMessage: '', invalidationMessage: '', urlText: '' },
    stateData: {
      online: true, daemon_alive: true, heartbeat_ts: 1, busy: false, busy_pkg: '',
      device: { firmware: '44.07.33.32', hardware: ['vp2'] },
      self_update: {}, update_prompt: null, media_cache: {}, catalog: [], installed: [],
      sources: [{ id: 'legacy_feed', name: 'Legacy Feed', url: 'https://example.invalid/legacy/nactopus.json',
                  official: false, enabled: true, verified: false, unsigned: true,
                  install_allowed: false, trusted_unsigned: false, status: 'synced', stale: false,
                  package_count: 3, last_success: 1700000000, last_attempt: 1700000100 }],
      active_job: null, queue: [], last_request: null, last_result: null
    }
  });
  const legacyRow = reapproveApp.stateData.sources[0];
  assert.strictEqual(reapproveApp.sourceNeedsUnsignedApproval(legacyRow), true);
  assert.strictEqual(reapproveApp.sourceNeedsReapproval(legacyRow), true);
  assert.strictEqual(reapproveApp.openSourceReapproval({ ...legacyRow, official: true }), false);
  assert.strictEqual(reapproveApp.openSourceReapproval(legacyRow), true);
  assert.strictEqual(reapproveApp.addSourceOpen, true);
  assert.strictEqual(reapproveApp.addSourceSheet.urlText, legacyRow.url);
  const reapproveReq = reapproveApp._writes[0];
  assert.strictEqual(reapproveReq.action, 'source_preview');
  assert.strictEqual(reapproveReq.url, legacyRow.url);
  reapproveApp.acceptState(reapproveApp._state({
    sources: reapproveApp.stateData.sources,
    last_result: { id: reapproveReq.id, ok: true, data: {
      preview_token: 'reapprove-tok', url: legacyRow.url, name: legacyRow.name, count: 3,
      fingerprint: null, verified: false, unsigned: true, existing: true,
      install_allowed: false, trusted_unsigned: false
    } }
  }));
  assert.strictEqual(reapproveApp.confirmSourceAdd(legacyRow.url, 'reapprove-tok', '', ''), true);
  const reapproveAdd = reapproveApp._writes[reapproveApp._writes.length - 1];
  assert.strictEqual(reapproveAdd.action, 'source_add');
  assert.strictEqual(reapproveAdd.preview_token, 'reapprove-tok');
  assert.strictEqual(reapproveAdd.trust_unsigned, true);
  reapproveApp.acceptState(reapproveApp._state({
    last_result: { id: reapproveAdd.id, ok: true, data: { source_id: 'legacy_feed', trusted_unsigned: true, install_allowed: true } }
  }));
  // Already-trusted or verified sources do not need reapproval.
  assert.strictEqual(reapproveApp.sourceNeedsUnsignedApproval({ ...legacyRow, trusted_unsigned: true, install_allowed: true }), false);
  assert.strictEqual(reapproveApp.sourceNeedsUnsignedApproval({ ...legacyRow, verified: true, unsigned: false, browse_only: false, trusted_unsigned: false, install_allowed: true, signature_status: 'verified' }), false);
  assert.strictEqual(reapproveApp.sourceNeedsUnsignedApproval({ ...legacyRow, key_changed: true }), false);

  const detailStale = emptyApp.sourceDetailLine({ stale: true, error_code: 'http', http_status: 503, error: 'down', package_count: 0, status: 'never', url: 'https://example.invalid' });
  assert.ok(detailStale.includes('STALE CACHE'));
  assert.ok(detailStale.includes('HTTP 503'));
  assert.ok(detailStale.includes('No cached catalog'));
}

// Settings reset confirmation and reject paths.
{
  const installedDemo = [{ id: 'demo', source_id: 'official', name: 'Demo' }];
  const vmApp = makeAppVm({
    settingsView: { dirty: true, draftRevision: 5, feedback: '' },
    configuringPkg: { id: 'demo', source_id: 'official' }
  });
  assert.strictEqual(vmApp.sendRequest('set_config', 'demo', { mode: 'A' }, 5, { approve_reset: true }), true);
  const req = vmApp._writes[0];
  assert.strictEqual(req.action, 'set_config');
  assert.strictEqual(req.values.mode, 'A');
  assert.strictEqual(req.approve_reset, true);
  vmApp.acceptState(vmApp._state({
    installed: installedDemo,
    last_result: { id: req.id, ok: false, code: 'confirmation_required', message: 'Invalid settings will be reset',
                   data: { removed: ['old_key'], incompatible: ['level'], confirmation_token: 'ct-1' } }
  }));
  assert.ok(vmApp.pendingReset);
  assert.strictEqual(vmApp.confirmOpen, true);
  assert.strictEqual(vmApp.topModal(), 'confirm');
  assert.ok(vmApp.resetDetailsText().includes('Removed settings: old_key'));
  assert.ok(vmApp.resetDetailsText().includes('Incompatible settings: level'));
  assert.strictEqual(vmApp.confirmResetApply(), true);
  const confirmReq = vmApp._writes[1];
  assert.strictEqual(confirmReq.action, 'set_config');
  assert.strictEqual(confirmReq.approve_reset, true);
  assert.strictEqual(confirmReq.confirmation_token, 'ct-1');
  assert.strictEqual(confirmReq.values.mode, 'A');
  assert.strictEqual(vmApp.confirmOpen, false);
  vmApp.acceptState(vmApp._state({
    installed: installedDemo,
    last_result: { id: confirmReq.id, ok: true, data: {} }
  }));
  assert.strictEqual(vmApp.pendingReset, null);
  assert.strictEqual(vmApp.settingsView.dirty, false);
  assert.strictEqual(vmApp.settingsView.feedback, 'Settings applied.');
  // Reject path.
  vmApp.pendingRequestId = ''; vmApp.busyGlobal = false;
  assert.strictEqual(vmApp.sendRequest('set_config', 'demo', { mode: 'B' }, 6), true);
  const req2 = vmApp._writes[2];
  vmApp.acceptState(vmApp._state({
    installed: installedDemo,
    last_result: { id: req2.id, ok: false, code: 'confirmation_required', message: 'Reset required',
                   data: { removed: ['x'] } }
  }));
  assert.strictEqual(vmApp.confirmOpen, true);
  vmApp.rejectReset();
  assert.strictEqual(vmApp.pendingReset, null);
  assert.strictEqual(vmApp.confirmOpen, false);
  assert.strictEqual(vmApp.topModal(), '');
}

// Modal stack, back navigation and focus restoration.
{
  let focusCalls = 0;
  const vmApp = makeAppVm({ forceActiveFocus() { focusCalls++; } });
  assert.strictEqual(vmApp.openSearch(), undefined);
  assert.strictEqual(vmApp.searchSheetOpen, true);
  assert.strictEqual(vmApp.topModal(), 'search');
  vmApp.openDetail({ id: 'a', source_id: 's1' });
  assert.strictEqual(vmApp.selectedPkg, null);
  assert.strictEqual(vmApp.topModal(), 'search');
  vmApp.handleBack();
  assert.strictEqual(vmApp.searchSheetOpen, false);
  assert.strictEqual(vmApp.topModal(), '');
  assert.ok(focusCalls >= 1);
  vmApp.openDetail({ id: 'a', source_id: 's1' });
  assert.strictEqual(vmApp.topModal(), 'detail');
  vmApp.openPlanApproval({ operation: 'install', token: 't', steps: [], warnings: [] });
  assert.deepStrictEqual(Array.from(vmApp.modalStack), ['detail', 'plan']);
  vmApp.handleBack();
  assert.deepStrictEqual(Array.from(vmApp.modalStack), ['detail']);
  assert.ok(vmApp.selectedPkg);
  vmApp.handleBack();
  assert.strictEqual(vmApp.selectedPkg, null);
  assert.strictEqual(vmApp.topModal(), '');
  vmApp.openMyApps();
  assert.strictEqual(vmApp.myAppsOpen, true);
  assert.strictEqual(vmApp.topModal(), 'myApps');
  vmApp.handleBack();
  assert.strictEqual(vmApp.myAppsOpen, false);
  // Source preview invalidation resets the preview without closing the sheet.
  vmApp.openAddSource();
  assert.strictEqual(vmApp.topModal(), 'addSource');
  vmApp.sourcePreview = { preview_token: 'x' };
  vmApp.sourcePreview = null;
  vmApp.closeAddSource();
  assert.strictEqual(vmApp.addSourceOpen, false);
}

// Stable selection by source and ID across refresh.
{
  const vmApp = makeAppVm();
  const officialA = { id: 'same', source_id: 'official', name: 'Official A' };
  const extraA = { id: 'same', source_id: 'extra', name: 'Extra A' };
  vmApp.stateData = Object.assign({}, vmApp.stateData, {
    catalog: [officialA, extraA],
    installed: [{ id: 'same', source_id: 'extra', name: 'Extra installed' }]
  });
  vmApp.selectedPkg = { id: 'same', source_id: 'extra' };
  vmApp.syncOpenSheets(false, '', -1);
  assert.strictEqual(vmApp.selectedPkg, extraA);
  vmApp.stateData = Object.assign({}, vmApp.stateData, {
    catalog: [{ ...extraA, version: '1.1.0' }, { ...officialA, version: '1.0.0' }]
  });
  const refreshed = vmApp.stateData.catalog[0];
  vmApp.syncOpenSheets(false, '', -1);
  assert.strictEqual(vmApp.selectedPkg, refreshed);
  assert.strictEqual(vmApp.selectedPkg.source_id, 'extra');
  assert.strictEqual(vmApp.findInstalledById('same', 'extra').name, 'Extra installed');
  assert.strictEqual(vmApp.findInstalledById('same', 'official'), null);
  assert.strictEqual(vmApp.packageKey(officialA) !== vmApp.packageKey(extraA), true);
  vmApp.stateData = Object.assign({}, vmApp.stateData, {
    active_job: { id: 'j', action: 'update', package: 'same', source_id: 'extra', phase: 'downloading', percent: 10 },
    queue: [{ id: 'q', action: 'install', package: 'same', source_id: 'official', status: 'queued' }]
  });
  assert.strictEqual(vmApp.jobForPackage('same', 'extra').state, 'active');
  assert.strictEqual(vmApp.jobForPackage('same', 'official').state, 'queued');
  // Removing the selected package closes the detail modal cleanly.
  vmApp.modalStack = ['detail']; vmApp.modalCount = 1;
  vmApp.stateData = Object.assign({}, vmApp.stateData, { catalog: [], installed: [] });
  vmApp.syncOpenSheets(false, '', -1);
  assert.strictEqual(vmApp.selectedPkg, null);
  assert.strictEqual(vmApp.topModal(), '');
}

// Dynamic settings schema validation and reset approval detection.
{
  const schemaStart = dynamicSettingsSrc.indexOf('function schemaFields()');
  const schemaEnd = dynamicSettingsSrc.indexOf('\n    onPkgChanged:', schemaStart);
  const changedStart = dynamicSettingsSrc.indexOf('onPkgChanged:');
  const changedBodyStart = dynamicSettingsSrc.indexOf('{', changedStart) + 1;
  const changedBodyEnd = dynamicSettingsSrc.indexOf('\n    }', changedBodyStart);
  const settingsResetVm = vm.createContext({
    pkg: {
      id: 'demo',
      settings_schema: [
        { key: 'enabled', type: 'toggle', default: true },
        { key: 'level', type: 'slider', min: 0, max: 10, step: 2, default: 4 },
        { key: 'mode', type: 'select', options: ['A', 'B'], default: 'A' }
      ],
      settings_values: { enabled: 'yes', level: 5, mode: 'A', removed_key: true }
    },
    loadedPkgId: '', dirty: false, feedback: 'old', draftRevision: 7, draftValues: { stale: true },
    resetApproved: false, resetKeys: []
  });
  vm.runInContext(dynamicSettingsSrc.slice(schemaStart, schemaEnd), settingsResetVm);
  vm.runInContext('(function() {' + dynamicSettingsSrc.slice(changedBodyStart, changedBodyEnd) + '\n})()', settingsResetVm);
  const setValueStart = dynamicSettingsSrc.indexOf('function setValue');
  const setValueEnd = dynamicSettingsSrc.indexOf('\n    Rectangle {', setValueStart);
  vm.runInContext(dynamicSettingsSrc.slice(setValueStart, setValueEnd), settingsResetVm);
  assert.deepStrictEqual(Array.from(settingsResetVm.resetKeys, item => item.key + ':' + item.reason).sort(),
    ['enabled:incompatible', 'level:incompatible', 'removed_key:removed']);
  assert.strictEqual(settingsResetVm.resetApproved, false);
  assert.strictEqual(settingsResetVm.dirty, true);
  assert.deepStrictEqual(Object.assign({}, settingsResetVm.draftValues), { enabled: true, level: 4, mode: 'A' });
  assert.ok(settingsResetVm.resetMessage().includes('Removed: removed_key'));
  assert.ok(settingsResetVm.resetMessage().includes('Incompatible: enabled, level'));
  const f = settingsResetVm.schemaFields();
  const toggleField = f[0], sliderField = f[1], selectField = f[2];
  assert.strictEqual(settingsResetVm.settingValueValid(toggleField, true), true);
  assert.strictEqual(settingsResetVm.settingValueValid(toggleField, false), true);
  assert.strictEqual(settingsResetVm.settingValueValid(toggleField, 1), false);
  assert.strictEqual(settingsResetVm.settingValueValid(sliderField, 0), true);
  assert.strictEqual(settingsResetVm.settingValueValid(sliderField, 10), true);
  assert.strictEqual(settingsResetVm.settingValueValid(sliderField, 5), false);
  assert.strictEqual(settingsResetVm.settingValueValid(sliderField, 12), false);
  assert.strictEqual(settingsResetVm.settingValueValid(sliderField, 2.5), false);
  assert.strictEqual(settingsResetVm.settingValueValid({ type: 'slider', min: 0, max: 10, step: 0 }, 0), false);
  assert.strictEqual(settingsResetVm.settingValueValid(selectField, 'A'), true);
  assert.strictEqual(settingsResetVm.settingValueValid(selectField, 'C'), false);
  assert.strictEqual(settingsResetVm.settingValueValid({ type: 'select', options: ['A', 'A'] }, 'A'), false);
  settingsResetVm.resetApproved = true;
  settingsResetVm.dirty = false;
  settingsResetVm.setValue('mode', 'C');
  assert.strictEqual(settingsResetVm.draftValues.mode, 'A');
  settingsResetVm.setValue('unknown', 'x');
  assert.strictEqual(Object.prototype.hasOwnProperty.call(settingsResetVm.draftValues, 'unknown'), false);
  settingsResetVm.setValue('mode', 'B');
  assert.strictEqual(settingsResetVm.draftValues.mode, 'B');
  assert.strictEqual(settingsResetVm.dirty, true);
  assert.strictEqual(settingsResetVm.draftRevision, 1);
}

// Discover Sources flow, fetch_directory response, auto-preview, and modal back.
{
  const vmApp = makeAppVm();
  assert.strictEqual(vmApp.openDiscoverSources(), true);
  assert.strictEqual(vmApp.discoverOpen, true);
  assert.strictEqual(vmApp.topModal(), 'discover');
  assert.strictEqual(vmApp.directoryLoading, true);
  assert.strictEqual(vmApp._writes.length, 1);
  const dirReq = vmApp._writes[0];
  assert.strictEqual(dirReq.action, 'fetch_directory');
  assert.strictEqual(Object.prototype.hasOwnProperty.call(dirReq, 'package'), false);
  // Refresh while a request is in flight reports a clean error instead of overlapping.
  assert.strictEqual(vmApp.loadDirectory(), false);
  assert.strictEqual(vmApp.directoryLoading, false);
  assert.ok(vmApp.directoryError !== '');
  // Reopen loading state and complete the original request.
  vmApp.directoryLoading = true;
  vmApp.directoryError = '';
  const listed = [
    { id: 'comm', name: 'Community Pack', author: 'Marko', description: 'Extra tweaks',
      tags: ['audio', 'utility'], url: 'https://example.invalid/community.json' }
  ];
  vmApp.acceptState(vmApp._state({
    last_ack_id: dirReq.id,
    last_result: { id: dirReq.id, ok: true, code: 'ok', message: '', data: { sources: listed } }
  }));
  assert.strictEqual(vmApp.directoryLoading, false);
  assert.strictEqual(vmApp.directoryError, '');
  assert.strictEqual(vmApp.directorySources.length, 1);
  assert.strictEqual(vmApp.directorySources[0].name, 'Community Pack');
  // Selecting Add closes Discover, opens AddSourceSheet pre-filled and previews once.
  assert.strictEqual(vmApp.addDiscoveredSource(' https://example.invalid/community.json '), true);
  assert.strictEqual(vmApp.discoverOpen, false);
  assert.strictEqual(vmApp.topModal(), 'addSource');
  assert.strictEqual(vmApp.addSourceOpen, true);
  assert.strictEqual(vmApp.addSourceSheet.urlText, 'https://example.invalid/community.json');
  const previewReq = vmApp._writes[vmApp._writes.length - 1];
  assert.strictEqual(previewReq.action, 'source_preview');
  assert.strictEqual(previewReq.url, 'https://example.invalid/community.json');
  // Failed directory fetch surfaces the message in the sheet.
  vmApp.pendingRequestId = ''; vmApp.busyGlobal = false;
  vmApp.closeAddSource();
  vmApp.directoryError = '';
  vmApp.directoryLoading = true;
  vmApp.discoverOpen = true;
  vmApp.pushModal('discover');
  assert.strictEqual(vmApp.loadDirectory(), true);
  const failReq = vmApp._writes[vmApp._writes.length - 1];
  vmApp.acceptState(vmApp._state({
    last_ack_id: failReq.id,
    last_result: { id: failReq.id, ok: false, code: 'offline', message: 'Network unavailable', data: {} }
  }));
  assert.strictEqual(vmApp.directoryLoading, false);
  assert.ok(vmApp.directoryError.length > 0);
  assert.strictEqual(vmApp.discoverOpen, true);
  assert.strictEqual(vmApp.handleBack(), undefined);
  assert.strictEqual(vmApp.discoverOpen, false);
  assert.strictEqual(vmApp.topModal(), '');
  // Offline open still shows the sheet with a calm error.
  vmApp.daemonOnline = false;
  assert.strictEqual(vmApp.openDiscoverSources(), true);
  assert.strictEqual(vmApp.discoverOpen, true);
  assert.strictEqual(vmApp.directoryLoading, false);
  assert.ok(vmApp.directoryError.includes('offline'));
  vmApp.closeDiscoverSources();
  assert.strictEqual(vmApp.discoverOpen, false);
}

// Enable toggle plan -> Approve apply_plan ACK detection under non-busy completion
// and without polling starvation when a slow read is still in flight.
{
  const vmApp = makeAppVm({
    installed: [{ id: 'hello', source_id: 'official', name: 'Hello', enabled: false }]
  });
  vmApp.stateData = Object.assign({}, vmApp.stateData, {
    installed: [{ id: 'hello', source_id: 'official', name: 'Hello', enabled: false }]
  });
  assert.strictEqual(vmApp.requestPlan('enable', 'hello', 'official'), true);
  const planReq = vmApp._writes[0];
  assert.strictEqual(planReq.action, 'plan');
  assert.strictEqual(planReq.operation, 'enable');
  assert.ok(vmApp.ackTimeout.running);
  // Snapshot acknowledges via last_ack_id only (not busy yet).
  vmApp.acceptState(vmApp._state({ last_ack_id: planReq.id }));
  assert.strictEqual(vmApp.pendingAcked, true);
  assert.strictEqual(vmApp.ackTimeout.running, false);
  assert.strictEqual(vmApp.execTimeout.running, true);
  assert.strictEqual(vmApp.pendingRequestId, planReq.id);
  // Completion result with no busy snapshot still terminates the request and opens the plan sheet.
  vmApp.acceptState(vmApp._state({
    last_ack_id: planReq.id,
    last_result: { id: planReq.id, ok: true, code: 'ok', message: '', data: {
      plan_token: 'enable-token', steps: [{ action: 'enable', pkg: 'hello', source_id: 'official' }],
      requires_reboot: false, warnings: []
    } }
  }));
  assert.strictEqual(vmApp.pendingPlan.token, 'enable-token');
  assert.strictEqual(vmApp.topModal(), 'plan');
  assert.ok(vmApp.ackTimeout.running === false && vmApp.execTimeout.running === false);
  assert.strictEqual(vmApp.approvePlan(), true);
  const applyReq = vmApp._writes[1];
  assert.strictEqual(applyReq.action, 'apply_plan');
  assert.strictEqual(applyReq.plan_token, 'enable-token');
  assert.ok(vmApp.ackTimeout.running);
  // Some snapshots omit last_ack_id but carry the matching result id.
  vmApp.acceptState(vmApp._state({
    last_result: { id: applyReq.id, ok: true, code: 'ok', message: '', data: {} }
  }));
  assert.strictEqual(vmApp.pendingPlan, null);
  assert.strictEqual(vmApp.topModal(), '');
  assert.strictEqual(vmApp.lastError, '');
  assert.strictEqual(vmApp.ackTimeout.running, false);

  // A slow in-flight poll must not be superseded by the next timer tick.
  const pollVm = makeAppVm();
  const opened = [];
  pollVm.XMLHttpRequest = class {
    open(method, url) { this.method = method; this.url = url; opened.push(this); }
    send() { /* intentionally held open */ }
  };
  pollVm.XMLHttpRequest.DONE = 4;
  pollVm.pollState();
  assert.strictEqual(opened.length, 1);
  assert.strictEqual(pollVm.pollInFlight, true);
  pollVm.pollState();
  assert.strictEqual(opened.length, 1, 'second poll must wait for the in-flight read');
  // Completing with a stale snapshot still clears the in-flight guard.
  opened[0].readyState = 4;
  opened[0].status = 0;
  opened[0].responseText = JSON.stringify({
    daemon_alive: true, heartbeat_ts: 3, busy: false, busy_pkg: '', online: true,
    sources: [], catalog: [], installed: [], last_request: null, last_result: null
  });
  opened[0].onreadystatechange();
  assert.strictEqual(pollVm.pollInFlight, false);
  pollVm.pollState();
  assert.strictEqual(opened.length, 2);
}

// nactopus self-update source display in the main app VM.
{
  const vmApp = makeAppVm();
  const selfUpdate = { id: 'nactopus', name: 'Nactopus', official: true, removable: false,
    bundled_official: true, enabled: true, verified: false, install_allowed: true,
    status: 'error', error_code: 'not_found', package_count: 0, url: 'https://github.com/rootedetc/Nactopus' };
  const meta = vmApp.sourceRowMetaLine(selfUpdate, [selfUpdate]);
  assert.ok(meta.includes('Store self-updates'));
  assert.ok(meta.includes('System source'));
  assert.ok(meta.includes('No update published yet'));
  assert.ok(!meta.includes('0 packages'));
  assert.ok(!meta.includes('Browse-only'));
  assert.ok(!meta.includes('Error'));
  const detail = vmApp.sourceDetailLine(selfUpdate);
  assert.ok(detail.includes('No update published yet'));
  assert.ok(!detail.includes('not_found'));
  assert.strictEqual(vmApp.sourceIsFailed(selfUpdate), false);
}

console.log(`PASS: ${files.length} UI files checked, NactopusApp.qml IPC/queue/search/sort verified, UpdateNotifier & SearchKeyboardSheet verified, NactopusTheme.js loaded.`);
