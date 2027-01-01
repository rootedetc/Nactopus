#!/usr/bin/env node
// Tests for Sources tab compact verified badges, tappable synced/failed summary,
// SourceSyncSheet wiring, modal/back handling, and divider deduplication.
'use strict';

const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert');

const ROOT = path.resolve(__dirname, '..');
const UI_DIR = path.join(ROOT, 'ui');
const APP_PATH = path.join(UI_DIR, 'NactopusApp.qml');
const THEME_PATH = path.join(UI_DIR, 'NactopusTheme.js');
const OFFICIAL_BADGE_PNG = path.join(UI_DIR, 'assets', 'verified-official.png');
const COMMUNITY_BADGE_PNG = path.join(UI_DIR, 'assets', 'verified-community.png');

const appSrc = fs.readFileSync(APP_PATH, 'utf8');
const themeSrc = fs.readFileSync(THEME_PATH, 'utf8').replace(/^\s*\.pragma\s+library\s*$/m, '');
const themeCtx = vm.createContext({});
vm.runInContext(themeSrc, themeCtx);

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

function readPngInfo(filePath) {
  const buf = fs.readFileSync(filePath);
  const sig = buf.slice(0, 8);
  assert.deepStrictEqual(sig, Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), filePath + ' is not a PNG');
  const width = buf.readUInt32BE(16);
  const height = buf.readUInt32BE(20);
  const colorType = buf[25];
  return { buf, width, height, colorType };
}

// 1. Badge assets: valid distinct compact RGBA PNGs, never SVG in QML.
assert.ok(fs.existsSync(OFFICIAL_BADGE_PNG), 'Missing verified-official.png');
assert.ok(fs.existsSync(COMMUNITY_BADGE_PNG), 'Missing verified-community.png');
const officialPng = readPngInfo(OFFICIAL_BADGE_PNG);
const communityPng = readPngInfo(COMMUNITY_BADGE_PNG);
assert.strictEqual(officialPng.colorType, 6, 'verified-official.png must be RGBA');
assert.strictEqual(communityPng.colorType, 6, 'verified-community.png must be RGBA');
assert.ok(officialPng.width >= 32 && officialPng.width <= 128 && officialPng.width === officialPng.height, 'Official badge should be square compact PNG');
assert.ok(communityPng.width >= 32 && communityPng.width <= 128 && communityPng.width === communityPng.height, 'Community badge should be square compact PNG');
assert.notStrictEqual(Buffer.compare(officialPng.buf, communityPng.buf), 0, 'Official and community badges must be distinct images');
assert.doesNotMatch(appSrc, /\.svg\b/i, 'NactopusApp.qml must reference .png assets, not .svg');
assert.ok(appSrc.includes('assets/verified-official.png'), 'NactopusApp.qml must wire verified-official.png');
assert.ok(appSrc.includes('assets/verified-community.png'), 'NactopusApp.qml must wire verified-community.png');

// 2. QtQuick 2.0 / ES5 compliance check on NactopusApp.qml.
const cleanApp = stripCommentsAndStrings(appSrc);
assert.doesNotMatch(cleanApp, /\blet\s+|\bconst\s+|=>|`/);
assert.doesNotMatch(cleanApp, /\bradius\s*:/);
assert.doesNotMatch(cleanApp, /\.(?:includes|startsWith|endsWith)\s*\(|Object\.assign\s*\(/);

// 3. Tappable summary button structure (outside enabled: app.canEdit so it works offline/busy).
const toolsStart = appSrc.indexOf('id: tools');
const listStart = appSrc.indexOf('id: items', toolsStart);
assert.ok(toolsStart > 0 && listStart > toolsStart, 'Missing tools/items sections');
const toolsBlock = appSrc.slice(toolsStart, listStart);
assert.ok(toolsBlock.includes('id: sourceSyncSummaryButton'), 'Missing tappable sourceSyncSummaryButton');
assert.ok(toolsBlock.includes('onClicked: app.openSourceSync()'), 'Summary button must open SourceSyncSheet');
assert.ok(toolsBlock.includes('app.sourceSyncSummaryText(app.displaySources)'), 'Summary button must display sourceSyncSummaryText');
assert.ok(toolsBlock.includes('summaryCounts.failed > 0'), 'Summary button must highlight failures');

const actionRowStart = toolsBlock.indexOf('visible: app.activeTab === "sources"');
const actionRowEnd = toolsBlock.indexOf('id: sourceSyncSummaryButton');
assert.ok(actionRowStart > 0 && actionRowEnd > actionRowStart, 'Summary button must follow sources action row');
const actionRowBlock = toolsBlock.slice(actionRowStart, actionRowEnd);
assert.ok(actionRowBlock.includes('enabled: app.canEdit'), 'Action buttons stay gated by canEdit');
assert.strictEqual(toolsBlock.slice(actionRowEnd).indexOf('enabled: app.canEdit'), -1, 'Summary button must stay tappable when offline/busy');

// 4. Divider deduplication checks (header, tools, repoDelegate).
const headerBlock = appSrc.slice(appSrc.indexOf('id: header'), appSrc.indexOf('id: statusBar'));
assert.ok(!headerBlock.includes('global_header_bottom_line_color'), 'Header must not have duplicate full-width divider');
const toolsBottomDividers = (toolsBlock.match(/bottom:\s*parent\.bottom[\s\S]{0,40}height:\s*1\b|height:\s*1[\s\S]{0,40}bottom:\s*parent\.bottom/g) || []);
assert.strictEqual(toolsBottomDividers.length, 1, 'Sources tools bar should have exactly one bottom divider');

const repoStart = appSrc.indexOf('id: repoDelegate');
const addSheetStart = appSrc.indexOf('AddSourceSheet {', repoStart);
assert.ok(repoStart > 0 && addSheetStart > repoStart, 'Missing repoDelegate section');
const repoBlock = appSrc.slice(repoStart, addSheetStart);
assert.ok(!repoBlock.includes('Theme.sourceStatusText'), 'repoDelegate must not show individual Theme.sourceStatusText synced labels');
assert.ok(repoBlock.includes('id: verifiedBadge'), 'repoDelegate must render compact verifiedBadge Image');
assert.ok(repoBlock.includes('app.sourceBadgeAsset(repoRow.repo, app.displaySources)'), 'repoDelegate badge must bind to sourceBadgeAsset');
assert.ok(repoBlock.includes('app.sourceRowMetaLine(repoRow.repo, app.displaySources)'), 'repoDelegate must use sourceRowMetaLine');
assert.ok(repoBlock.includes('app.sourceDetailLine(repoRow.repo)'), 'repoDelegate must preserve sourceDetailLine');
assert.ok(repoBlock.includes('ToggleSwitch'), 'repoDelegate must keep ToggleSwitch');
assert.ok(repoBlock.includes('source_remove'), 'repoDelegate must keep Remove control');
assert.ok(
  repoBlock.includes('visible: repoRow.repo.removable !== false && repoRow.repo.id !== "nactopus"'),
  'repoDelegate Remove button must hide for non-removable nactopus and respect removable !== false'
);
assert.ok(repoBlock.includes('sourceNeedsUnsignedApproval'), 'repoDelegate must expose reapproval condition');
assert.ok(repoBlock.includes('openSourceReapproval'), 'repoDelegate must wire reapproval action');
assert.ok(appSrc.includes('trust_unsigned'), 'NactopusApp must wire trust_unsigned');
assert.ok(appSrc.includes('install_allowed'), 'NactopusApp must respect install_allowed');
assert.ok(appSrc.includes('trusted_unsigned'), 'NactopusApp must respect trusted_unsigned');
assert.ok(!/anchors\.top:\s*parent\.top[\s\S]{0,60}height:\s*1\b/.test(repoBlock), 'repoDelegate must not add a top divider that duplicates previous row bottom divider');
const repoBottomDividers = (repoBlock.match(/height:\s*1;\s*anchors\.bottom:\s*parent\.bottom/g) || []);
assert.strictEqual(repoBottomDividers.length, 1, 'repoDelegate must have exactly one bottom divider');

// 5. SourceSyncSheet wiring contract (Neon-owned component).
const sheetMatch = appSrc.match(/SourceSyncSheet\s*\{([\s\S]*?)\}/);
assert.ok(sheetMatch, 'Missing SourceSyncSheet wiring in NactopusApp.qml');
const sheetBody = sheetMatch[1];
assert.ok(sheetBody.includes('anchors.fill: parent'), 'SourceSyncSheet must fill parent');
assert.ok(sheetBody.includes('visible: app.sourceSyncOpen'), 'SourceSyncSheet must bind visible to app.sourceSyncOpen');
assert.ok(sheetBody.includes('sources: app.displaySources'), 'SourceSyncSheet must bind sources array to app.displaySources');
assert.ok(sheetBody.includes('onCloseRequested: app.closeSourceSync()'), 'SourceSyncSheet must wire onCloseRequested');
assert.ok(!/\bu\s*:/.test(sheetBody), 'SourceSyncSheet must not pass undeclared u property');

// 6. Behavioral VM tests for source helpers and modal/back handling.
function makeVm(overrides) {
  let focusCalls = 0;
  const base = {
    shown: true, modalStack: [], modalCount: 0, lastFocusTarget: 'store',
    selectedPkg: null, configuringPkg: null, addSourceOpen: false, searchSheetOpen: false,
    myAppsOpen: false, sourceSyncOpen: false, reinstallSheetOpen: false, confirmOpen: false,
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
    addSourceSheet: { errorMessage: '', invalidationMessage: '' },
    Theme: themeCtx,
    stateData: { online: true, daemon_alive: true, heartbeat_ts: 1, sources: [], catalog: [], installed: [] },
    forceActiveFocus() { focusCalls++; },
    closeRequested() { this._closed = (this._closed || 0) + 1; },
    XMLHttpRequest: class { open() {} send() {} }
  };
  const ctx = vm.createContext(Object.assign(base, overrides || {}));
  ctx.app = ctx;
  Object.defineProperty(ctx, 'sourcesList', { get() { return (ctx.stateData && ctx.stateData.sources) || []; }, configurable: true });
  Object.defineProperty(ctx, 'displaySources', { get() { return ctx.buildDisplaySources(); }, configurable: true });
  Object.defineProperty(ctx, '_focusCalls', { get() { return focusCalls; }, configurable: true });
  vm.runInContext(appSrc.slice(appSrc.indexOf('function filteredCatalog'), appSrc.indexOf('Component.onCompleted')), ctx);
  return ctx;
}

const vmApp = makeVm();

// Two built-in default sources: non-removable main Nactopus source plus
// removable Nactopus Demo Source showcase source.
const defaultSources = Array.from(vmApp.buildDisplaySources());
assert.strictEqual(defaultSources.length, 2, 'Empty state must bootstrap both built-in sources');
assert.strictEqual(defaultSources[0].id, 'nactopus');
assert.strictEqual(defaultSources[0].name, 'Nactopus');
assert.strictEqual(defaultSources[0].official, true);
assert.strictEqual(defaultSources[0].removable, false);
assert.strictEqual(defaultSources[0].bundled_official, true);
assert.strictEqual(defaultSources[0].install_allowed, true);
assert.strictEqual(defaultSources[0].url, 'https://github.com/rootedetc/Nactopus');
assert.strictEqual(defaultSources[1].id, 'official');
assert.strictEqual(defaultSources[1].name, 'Nactopus Demo Source');
assert.strictEqual(defaultSources[1].official, true);
assert.strictEqual(defaultSources[1].removable, true);
assert.strictEqual(defaultSources[1].bundled_official, true);
assert.strictEqual(defaultSources[1].install_allowed, true);
assert.strictEqual(defaultSources[1].url, 'https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json');
assert.strictEqual(vmApp.findOfficialSource().id, 'nactopus');
assert.strictEqual(vmApp.sourceBadgeKind(defaultSources[0], defaultSources), 'official');
assert.strictEqual(vmApp.sourceBadgeAsset(defaultSources[0], defaultSources), 'assets/verified-official.png');
assert.strictEqual(vmApp.sourceBadgeLabel(defaultSources[0], defaultSources), 'OFFICIAL');
assert.strictEqual(vmApp.sourceBadgeKind(defaultSources[1], defaultSources), 'official');
assert.strictEqual(vmApp.sourceBadgeAsset(defaultSources[1], defaultSources), 'assets/verified-official.png');
assert.strictEqual(vmApp.sourceBadgeLabel(defaultSources[1], defaultSources), 'OFFICIAL');

// A removed Nactopus Demo Source stays removed once the daemon no
// longer returns it, while the main Nactopus source remains visible.
const nactopusOnlyVm = makeVm({
  stateData: { online: true, daemon_alive: true, heartbeat_ts: 1,
    sources: [{ id: 'nactopus', name: 'Nactopus', official: true, removable: false,
                bundled_official: true, enabled: true, verified: false, install_allowed: true,
                status: 'synced', package_count: 2, url: 'https://github.com/rootedetc/Nactopus' }],
    catalog: [], installed: [] }
});
const nactopusOnly = Array.from(nactopusOnlyVm.buildDisplaySources());
assert.strictEqual(nactopusOnly.length, 1, 'Removed official showcase must not be re-added');
assert.strictEqual(nactopusOnly[0].id, 'nactopus');
assert.strictEqual(nactopusOnlyVm.findOfficialSource().id, 'nactopus');

// Both daemon rows are preserved without duplicate defaults.
const bothState = [
  { id: 'nactopus', name: 'Nactopus', official: true, removable: false, bundled_official: true,
    enabled: true, verified: true, install_allowed: true, status: 'synced', package_count: 4,
    url: 'https://github.com/rootedetc/Nactopus' },
  { id: 'official', name: 'Nactopus Demo Source', official: true, removable: true, bundled_official: true,
    enabled: true, verified: false, trusted_unsigned: true, install_allowed: true, status: 'synced', package_count: 6,
    url: 'https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json' }
];
const bothVm = makeVm({
  stateData: { online: true, daemon_alive: true, heartbeat_ts: 1, sources: bothState, catalog: [], installed: [] }
});
const bothRows = Array.from(bothVm.buildDisplaySources());
assert.strictEqual(bothRows.length, 2);
assert.strictEqual(bothRows[0].id, 'nactopus');
assert.strictEqual(bothRows[1].id, 'official');
assert.strictEqual(bothVm.findOfficialSource().id, 'nactopus');

// Verification & badge distinction rules.
const nactopusVerified = { id: 'nactopus', name: 'Nactopus', official: true, removable: false, verified: true, enabled: true, status: 'synced', package_count: 3, url: 'https://github.com/rootedetc/Nactopus' };
const officialVerified = { id: 'official', name: 'Nactopus Demo Source', official: true, verified: true, enabled: true, status: 'synced', package_count: 12, url: 'https://example.invalid/official.json' };
const communityVerified = { id: 'comm_a', name: 'Community A', official: false, verified: true, enabled: true, status: 'synced', package_count: 1, url: 'https://example.invalid/comm.json' };
const officialSpoof = { id: 'spoof', name: 'Pretender', official: true, verified: true, enabled: true, status: 'synced', package_count: 2 };
const unverifiedOfficial = { id: 'official', name: 'Official', official: true, verified: false, browse_only: true, enabled: true, status: 'never', package_count: 0 };
const unverifiedCommunity = { id: 'legacy', name: 'Legacy Feed', official: false, verified: false, browse_only: true, enabled: true, status: 'synced', package_count: 4 };
const keyChangedSource = { id: 'comm_b', name: 'Rotated', official: false, verified: true, key_changed: true, enabled: true, status: 'synced', package_count: 3 };
const sigFalseSource = { id: 'comm_c', name: 'Bad Sig', official: false, verified: true, signature_verified: false, enabled: true, status: 'synced', package_count: 1 };
const sigStatusBad = { id: 'comm_d', name: 'Unsigned Status', official: false, verified: true, signature_status: 'unsigned', enabled: true, status: 'synced', package_count: 1 };
const sigStatusValid = { id: 'comm_e', name: 'Valid Status', official: false, verified: true, signature_status: 'valid', enabled: true, status: 'synced', package_count: 2 };
const unsignedFlag = { id: 'comm_f', name: 'Unsigned Flag', official: false, verified: true, unsigned: true, enabled: true, status: 'synced', package_count: 2 };

const listNormal = [officialVerified, communityVerified, unverifiedCommunity];
assert.strictEqual(vmApp.sourceBadgeKind(officialVerified, listNormal), 'official');
assert.strictEqual(vmApp.sourceBadgeAsset(officialVerified, listNormal), 'assets/verified-official.png');
assert.strictEqual(vmApp.sourceBadgeLabel(officialVerified, listNormal), 'VERIFIED OFFICIAL');

// Main built-in nactopus source gets the same official badge, including
// alongside the official showcase source.
const listTwoOfficial = [nactopusVerified, officialVerified, communityVerified];
assert.strictEqual(vmApp.sourceBadgeKind(nactopusVerified, listTwoOfficial), 'official');
assert.strictEqual(vmApp.sourceBadgeAsset(nactopusVerified, listTwoOfficial), 'assets/verified-official.png');
assert.strictEqual(vmApp.sourceBadgeLabel(nactopusVerified, listTwoOfficial), 'VERIFIED OFFICIAL');
assert.strictEqual(vmApp.sourceBadgeKind(officialVerified, listTwoOfficial), 'official');
assert.strictEqual(vmApp.sourceBadgeAsset(officialVerified, listTwoOfficial), 'assets/verified-official.png');
const nactopusMeta = vmApp.sourceRowMetaLine(nactopusVerified, listTwoOfficial);
assert.strictEqual(nactopusMeta, 'Store self-updates  ·  System source');
assert.ok(nactopusMeta.includes('Store self-updates'));
assert.ok(nactopusMeta.includes('System source'));
assert.ok(!nactopusMeta.includes('Browse-only'), 'nactopus self-update source must never show Browse-only');
assert.ok(!nactopusMeta.includes('3 packages'), 'nactopus self-update source must not show package count');
assert.strictEqual(vmApp.sourceRowMetaLine(officialVerified, listTwoOfficial), '12 packages  ·  Official');

// The built-in store self-update source with no published update is calm,
// never a raw "Error not_found" or "0 packages · Browse-only" row.
const nactopusMissing = {
  id: 'nactopus', name: 'Nactopus', official: true, removable: false, bundled_official: true,
  enabled: true, verified: false, install_allowed: true, status: 'error', stale: false,
  error_code: 'not_found', package_count: 0, url: 'https://github.com/rootedetc/Nactopus'
};
const nactopusMissingMeta = vmApp.sourceRowMetaLine(nactopusMissing, [nactopusMissing]);
assert.strictEqual(nactopusMissingMeta, 'Store self-updates  ·  System source  ·  No update published yet');
assert.ok(!nactopusMissingMeta.includes('0 packages'));
assert.ok(!nactopusMissingMeta.includes('Browse-only'));
assert.ok(!nactopusMissingMeta.includes('Error'));
assert.ok(!nactopusMissingMeta.includes('not_found'));
assert.strictEqual(vmApp.isSelfUpdateSource(nactopusMissing), true);
assert.strictEqual(vmApp.isSelfUpdateCalmStatus(nactopusMissing), true);
assert.strictEqual(vmApp.sourceIsFailed(nactopusMissing), false);
const nactopusMissingDetail = vmApp.sourceDetailLine(nactopusMissing);
assert.ok(nactopusMissingDetail.includes('No update published yet'));
assert.ok(!nactopusMissingDetail.includes('Error not_found'));
assert.ok(!nactopusMissingDetail.includes('0 packages'));
// A missing update feed never contributes a failed/issue summary badge either.
assert.strictEqual(vmApp.sourceSyncSummaryText([nactopusMissing]), '1 pending');

// Discover Sources sheet and daemon wiring are present.
assert.ok(appSrc.includes('DiscoverSourcesSheet'), 'NactopusApp must wire DiscoverSourcesSheet');
assert.ok(appSrc.includes('fetch_directory'), 'NactopusApp must dispatch fetch_directory');
assert.ok(appSrc.includes('openDiscoverSources'), 'NactopusApp must expose openDiscoverSources');
assert.ok(appSrc.includes('loadDirectory'), 'NactopusApp must expose directory refresh');
assert.ok(appSrc.includes('addDiscoveredSource'), 'NactopusApp must handle addSourceSelected');
assert.ok(appSrc.includes('openAddSourceWithUrl'), 'NactopusApp must open AddSourceSheet pre-filled with auto preview');
assert.ok(appSrc.includes('directorySources'), 'NactopusApp must store directory sources');
assert.ok(appSrc.includes('directoryLoading'), 'NactopusApp must track directory loading');
assert.ok(appSrc.includes('directoryError'), 'NactopusApp must track directory errors');
assert.ok(appSrc.includes('text: "Discover"'), 'Sources tab must include a Discover button');
assert.ok(!/Minimal NAND/i.test(appSrc), 'NactopusApp must not use Minimal NAND wording');
assert.ok(appSrc.includes('Minimal storage use'), 'NactopusApp must use minimal storage wording');

assert.strictEqual(vmApp.sourceBadgeKind(communityVerified, listNormal), 'community');
assert.strictEqual(vmApp.sourceBadgeAsset(communityVerified, listNormal), 'assets/verified-community.png');
assert.strictEqual(vmApp.sourceBadgeLabel(communityVerified, listNormal), 'VERIFIED COMMUNITY');

// Never mark unverified sources (including official, browse_only, unsigned, key_changed, bad signature_status).
for (const bad of [unverifiedOfficial, unverifiedCommunity, keyChangedSource, sigFalseSource, sigStatusBad, unsignedFlag, null, {}]) {
  assert.strictEqual(vmApp.sourceVerified(bad), false, 'Should be unverified: ' + JSON.stringify(bad));
  assert.strictEqual(vmApp.sourceBadgeKind(bad, [bad]), '', 'Must have empty badge kind: ' + JSON.stringify(bad));
  assert.strictEqual(vmApp.sourceBadgeAsset(bad, [bad]), '', 'Must have empty badge asset: ' + JSON.stringify(bad));
}
assert.strictEqual(vmApp.sourceBadgeKind(sigStatusValid, [sigStatusValid]), 'community');

// Optional signing: genuine bundled official demo gets the octopus badge even
// without keys; verified community gets the checkmark; unsigned third-party
// (trusted or not) gets no badge at all.
const officialDemo = { id: 'official', name: 'Nactopus Demo Source', official: true,
  verified: false, install_allowed: true, trusted_unsigned: true, unsigned: true, browse_only: false,
  signature_verified: false, signature_status: 'unsigned', key_changed: false,
  enabled: true, status: 'synced', package_count: 6, url: 'https://raw.githubusercontent.com/rootedetc/nactopus-demo-source/main/index.json' };
assert.strictEqual(vmApp.sourceBadgeKind(officialDemo, [officialDemo]), 'official');
assert.strictEqual(vmApp.sourceBadgeAsset(officialDemo, [officialDemo]), 'assets/verified-official.png');
assert.strictEqual(vmApp.sourceBadgeLabel(officialDemo, [officialDemo]), 'OFFICIAL');
assert.strictEqual(vmApp.sourceVerified(officialDemo), false);
assert.strictEqual(vmApp.sourceInstallAllowed(officialDemo), true);
assert.strictEqual(vmApp.sourceTrustedUnsigned(officialDemo), true);
assert.strictEqual(vmApp.sourceNeedsUnsignedApproval(officialDemo), false);
assert.strictEqual(vmApp.sourceRowMetaLine(officialDemo, [officialDemo]), '6 packages  ·  Official');

const trustedUnsigned = { id: 'unsigned_trusted', name: 'Unsigned Trusted', official: false,
  verified: false, install_allowed: true, trusted_unsigned: true, unsigned: true, browse_only: false,
  enabled: true, status: 'synced', package_count: 2, url: 'https://example.invalid/unsigned.json' };
assert.strictEqual(vmApp.sourceBadgeKind(trustedUnsigned, [trustedUnsigned]), '');
assert.strictEqual(vmApp.sourceBadgeAsset(trustedUnsigned, [trustedUnsigned]), '');
assert.strictEqual(vmApp.sourceBadgeLabel(trustedUnsigned, [trustedUnsigned]), 'UNSIGNED');
assert.strictEqual(vmApp.sourceVerified(trustedUnsigned), false);
assert.strictEqual(vmApp.sourceTrustedUnsigned(trustedUnsigned), true);
assert.strictEqual(vmApp.sourceInstallAllowed(trustedUnsigned), true);
assert.strictEqual(vmApp.sourceNeedsUnsignedApproval(trustedUnsigned), false);
assert.strictEqual(vmApp.sourceRowMetaLine(trustedUnsigned, [trustedUnsigned]), '2 packages  ·  Community  ·  Unsigned');

const untrustedUnsigned = { id: 'unsigned_pending', name: 'Unsigned Pending', official: false,
  verified: false, install_allowed: false, trusted_unsigned: false, unsigned: true, browse_only: true,
  signature_verified: false, signature_status: 'unsigned', key_changed: false,
  enabled: true, status: 'synced', package_count: 1, url: 'https://example.invalid/pending.json' };
assert.strictEqual(vmApp.sourceBadgeKind(untrustedUnsigned, [untrustedUnsigned]), '');
assert.strictEqual(vmApp.sourceNeedsUnsignedApproval(untrustedUnsigned), true);
assert.strictEqual(vmApp.sourceNeedsReapproval(untrustedUnsigned), true);
assert.strictEqual(vmApp.sourceRowMetaLine(untrustedUnsigned, [untrustedUnsigned]), '1 package  ·  Community  ·  Browse-only');
assert.ok(vmApp.sourceDetailLine(untrustedUnsigned).includes('reapprove'));

// Stale/error official demo keeps its genuine octopus identity but stays
// flagged as not installable; pinned signature/key failures never do.
const staleOfficialDemo = { ...officialDemo, stale: true, status: 'stale', error_code: 'http', http_status: 500, install_allowed: false };
assert.strictEqual(vmApp.sourceBadgeKind(staleOfficialDemo, [staleOfficialDemo]), 'official');
assert.strictEqual(vmApp.sourceInstallAllowed(staleOfficialDemo), false);
const unsignedFailureOfficial = { ...officialDemo, error_code: 'unsigned', trusted_unsigned: false, install_allowed: false, verified: false };
assert.strictEqual(vmApp.sourceBadgeKind(unsignedFailureOfficial, [unsignedFailureOfficial]), '');
const badSignatureOfficial = { ...officialDemo, error_code: 'bad_signature', signature_status: 'invalid', trusted_unsigned: false, install_allowed: false };
assert.strictEqual(vmApp.sourceBadgeKind(badSignatureOfficial, [badSignatureOfficial]), '');
assert.ok(vmApp.sourceDetailLine(badSignatureOfficial).includes('bad_signature'));

// Explicit install_allowed:false is respected even for a previously verified source.
const policyBlocked = { id: 'signed_blocked', name: 'Signed Blocked', official: false,
  verified: true, signature_status: 'verified', install_allowed: false, trusted_unsigned: false,
  enabled: true, status: 'synced', package_count: 1, url: 'https://example.invalid/blocked.json' };
assert.strictEqual(vmApp.sourceBadgeKind(policyBlocked, [policyBlocked]), 'community');
assert.strictEqual(vmApp.sourceInstallAllowed(policyBlocked), false);
assert.strictEqual(vmApp.sourceRowMetaLine(policyBlocked, [policyBlocked]), '1 package  ·  Community  ·  Browse-only');

// Signature/key failures stay unverified and are not offered as unsigned trust targets.
const failedSignature = { id: 'failed_sig', name: 'Failed Sig', official: false, verified: false,
  install_allowed: false, trusted_unsigned: false, key_changed: true, signature_status: 'invalid',
  enabled: true, status: 'stale', stale: true, error_code: 'key_changed', package_count: 0 };
assert.strictEqual(vmApp.sourceBadgeKind(failedSignature, [failedSignature]), '');
assert.strictEqual(vmApp.sourceNeedsUnsignedApproval(failedSignature), false);
assert.ok(vmApp.sourceDetailLine(failedSignature).includes('key_changed'));

// A spoof with the official URL/name but not the sole bundled id never gets the octopus.
const officialUrlSpoof = { id: 'spoof_official', name: 'Nactopus Demo Source', official: true,
  verified: true, install_allowed: true, enabled: true, status: 'synced', package_count: 1,
  url: 'https://example.invalid/official.json' };
assert.strictEqual(vmApp.sourceBadgeKind(officialUrlSpoof, [officialUrlSpoof, officialDemo]), 'community');
assert.strictEqual(vmApp.sourceBadgeAsset(officialUrlSpoof, [officialUrlSpoof, officialDemo]), 'assets/verified-community.png');

// Distinguish sole official source from spoofed official:true or duplicate id:'official'.
const listWithSpoof = [officialVerified, officialSpoof, communityVerified];
assert.strictEqual(vmApp.isSoleOfficialSource(officialVerified, listWithSpoof), true);
assert.strictEqual(vmApp.sourceBadgeKind(officialVerified, listWithSpoof), 'official');
assert.strictEqual(vmApp.isSoleOfficialSource(officialSpoof, listWithSpoof), false);
assert.strictEqual(vmApp.sourceBadgeKind(officialSpoof, listWithSpoof), 'community');
assert.strictEqual(vmApp.sourceBadgeAsset(officialSpoof, listWithSpoof), 'assets/verified-community.png');

const dupOfficialA = { id: 'official', official: true, verified: true, enabled: true, status: 'synced' };
const dupOfficialB = { id: 'official', official: true, verified: true, enabled: true, status: 'synced' };
assert.strictEqual(vmApp.isSoleOfficialSource(dupOfficialA, [dupOfficialA, dupOfficialB]), false);
assert.strictEqual(vmApp.sourceBadgeKind(dupOfficialA, [dupOfficialA, dupOfficialB]), 'community');
assert.strictEqual(vmApp.sourceBadgeKind(dupOfficialB, [dupOfficialA, dupOfficialB]), 'community');

// Duplicate nactopus ids are also rejected; each built-in id must be unique.
const dupNactopusA = { id: 'nactopus', official: true, verified: true, enabled: true, status: 'synced' };
const dupNactopusB = { id: 'nactopus', official: true, verified: true, enabled: true, status: 'synced' };
assert.strictEqual(vmApp.isSoleOfficialSource(dupNactopusA, [dupNactopusA, dupNactopusB]), false);
assert.strictEqual(vmApp.sourceBadgeKind(dupNactopusA, [dupNactopusA, dupNactopusB]), 'community');
assert.strictEqual(vmApp.sourceBadgeKind(dupNactopusB, [dupNactopusA, dupNactopusB]), 'community');

// Individual rows must NOT display "synced" labels.
const officialMeta = vmApp.sourceRowMetaLine(officialVerified, listNormal);
assert.strictEqual(officialMeta, '12 packages  ·  Official');
assert.doesNotMatch(officialMeta, /\bsynced\b/i);

const commMeta = vmApp.sourceRowMetaLine(communityVerified, listNormal);
assert.strictEqual(commMeta, '1 package  ·  Community');
assert.doesNotMatch(commMeta, /\bsynced\b/i);

const unverifiedMeta = vmApp.sourceRowMetaLine(unverifiedCommunity, listNormal);
assert.strictEqual(unverifiedMeta, '4 packages  ·  Community  ·  Browse-only');
assert.doesNotMatch(unverifiedMeta, /\bsynced\b/i);

const spoofMeta = vmApp.sourceRowMetaLine(officialSpoof, listWithSpoof);
assert.strictEqual(spoofMeta, '2 packages  ·  Community');
assert.doesNotMatch(spoofMeta, /\bOfficial\b/);

const staleSource = { id: 'stale_one', official: false, verified: true, enabled: true, status: 'synced', stale: true, package_count: 5 };
assert.strictEqual(vmApp.sourceRowMetaLine(staleSource, [staleSource]), '5 packages  ·  Community  ·  Stale');
assert.strictEqual(vmApp.sourceIsFailed(staleSource), true);
assert.strictEqual(vmApp.sourceIsSynced(staleSource), false);

const errorSource = { id: 'err_one', official: false, verified: false, enabled: true, status: 'synced', error_code: 'timeout', package_count: 0 };
assert.strictEqual(vmApp.sourceRowMetaLine(errorSource, [errorSource]), '0 packages  ·  Community  ·  Browse-only  ·  Error');
assert.strictEqual(vmApp.sourceIsFailed(errorSource), true);
assert.strictEqual(vmApp.sourceIsSynced(errorSource), false);

const disabledFailed = { id: 'off_one', official: false, verified: false, enabled: false, status: 'error', stale: true, error_code: 'http', package_count: 2 };
assert.strictEqual(vmApp.sourceRowMetaLine(disabledFailed, [disabledFailed]), '2 packages  ·  Community  ·  Browse-only  ·  Disabled');
assert.strictEqual(vmApp.sourceIsFailed(disabledFailed), false);
assert.strictEqual(vmApp.sourceIsSynced(disabledFailed), false);

const neverSource = { id: 'official', official: true, verified: false, browse_only: true, enabled: true, status: 'never', package_count: 0 };
assert.strictEqual(vmApp.sourceRowMetaLine(neverSource, [neverSource]), '0 packages  ·  Official  ·  Browse-only  ·  Pending');
assert.strictEqual(vmApp.sourceIsFailed(neverSource), false);
assert.strictEqual(vmApp.sourceIsSynced(neverSource), false);

// Aggregate synced/failed summary text & counts.
assert.strictEqual(vmApp.sourceSyncSummaryText([]), 'No sources');
assert.strictEqual(vmApp.sourceSyncSummaryText([disabledFailed]), '1 disabled');
assert.strictEqual(vmApp.sourceSyncSummaryText([officialVerified, communityVerified]), '2 synced');
assert.strictEqual(vmApp.sourceSyncSummaryText([officialVerified, staleSource, errorSource, disabledFailed]), '1 synced · 2 failed');
assert.strictEqual(vmApp.sourceSyncSummaryText([staleSource, errorSource]), '2 failed');
assert.strictEqual(vmApp.sourceSyncSummaryText([neverSource]), '1 pending');
assert.strictEqual(vmApp.sourceSyncSummaryText([officialVerified, errorSource, neverSource]), '1 synced · 1 failed · 1 pending');
assert.deepStrictEqual(
  Object.assign({}, vmApp.summarizeSources([officialVerified, staleSource, errorSource, neverSource, disabledFailed])),
  { total: 5, enabled: 4, synced: 1, failed: 2, disabled: 1, pending: 1 }
);

// Modal stack & back handling for SourceSyncSheet.
vmApp.openSourceSync();
assert.strictEqual(vmApp.sourceSyncOpen, true);
assert.strictEqual(vmApp.topModal(), 'sourceSync');
assert.strictEqual(vmApp.modalCount, 1);

// Cannot stack another top-level modal over SourceSyncSheet.
vmApp.openAddSource();
assert.strictEqual(vmApp.addSourceOpen, false);
assert.strictEqual(vmApp.topModal(), 'sourceSync');

// Back closes SourceSyncSheet and restores focus.
const beforeFocus = vmApp._focusCalls;
vmApp.handleBack();
assert.strictEqual(vmApp.sourceSyncOpen, false);
assert.strictEqual(vmApp.topModal(), '');
assert.strictEqual(vmApp.modalCount, 0);
assert.ok(vmApp._focusCalls > beforeFocus, 'Closing SourceSyncSheet must restore focus');

// Blocked from opening when another modal is on top.
vmApp.openSearch();
assert.strictEqual(vmApp.topModal(), 'search');
vmApp.openSourceSync();
assert.strictEqual(vmApp.sourceSyncOpen, false);
assert.strictEqual(vmApp.topModal(), 'search');
vmApp.handleBack();
assert.strictEqual(vmApp.topModal(), '');

// Works even when offline / daemon offline.
vmApp.daemonOnline = false;
vmApp.openSourceSync();
assert.strictEqual(vmApp.sourceSyncOpen, true);
assert.strictEqual(vmApp.topModal(), 'sourceSync');
vmApp.closeSourceSync();
assert.strictEqual(vmApp.sourceSyncOpen, false);
assert.strictEqual(vmApp.topModal(), '');

console.log('PASS: Sources compact verified badges, synced/failed summary, SourceSyncSheet wiring, modal/back, and divider checks passed.');
