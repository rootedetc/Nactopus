#!/usr/bin/env node
// Tests for SourceSyncSheet.qml: QtQuick 2.0 / UiKit 1.0 / ES5 compliance,
// public interface, and sync detail formatting logic.
'use strict';

const fs = require('fs');
const path = require('path');
const vm = require('vm');
const assert = require('assert');

const ROOT = path.resolve(__dirname, '..');
const SHEET_PATH = path.join(ROOT, 'ui', 'components', 'SourceSyncSheet.qml');
const THEME_PATH = path.join(ROOT, 'ui', 'NactopusTheme.js');

const sheetSrc = fs.readFileSync(SHEET_PATH, 'utf8');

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

// 1. QtQuick 2.0 / UiKit 1.0 / ES5 compliance
const cleanSheet = stripCommentsAndStrings(sheetSrc);
assert.match(sheetSrc, /^import QtQuick 2\.0$/m);
assert.match(sheetSrc, /^import UiKit 1\.0$/m);
assert.doesNotMatch(cleanSheet, /\bradius\s*:/);
assert.doesNotMatch(cleanSheet, /\blet\s+|\bconst\s+|=>|`/);
assert.doesNotMatch(cleanSheet, /\.(?:includes|startsWith|endsWith)\s*\(|Object\.assign\s*\(/);
assert.doesNotMatch(sheetSrc, /textFormat:\s*Text\.(?:RichText|StyledText|AutoText)/);
assert.doesNotMatch(sheetSrc, /\.svg\b/i);

// 2. Required public interface and native scrollable layout
assert.ok(sheetSrc.includes('property var sources: []'), 'Missing property var sources');
assert.ok(sheetSrc.includes('visible: false'), 'Popup should default visible: false');
assert.ok(sheetSrc.includes('signal closeRequested()'), 'Missing signal closeRequested()');
assert.ok(sheetSrc.includes('Quick.Flickable'), 'Missing scrollable Flickable');
assert.ok(sheetSrc.includes('NacScroller'), 'Missing NacScroller');
assert.ok(sheetSrc.includes('BackButton'), 'Missing UiKit BackButton');
assert.ok(sheetSrc.includes('LabelButton'), 'Missing UiKit LabelButton');

// 3. Evaluate helper functions in VM against NactopusTheme.js
const themeSrc = fs.readFileSync(THEME_PATH, 'utf8').replace(/^\s*\.pragma\s+library\s*$/m, '');
const themeCtx = vm.createContext({});
vm.runInContext(themeSrc, themeCtx);

const fnStart = sheetSrc.indexOf('function normalizedSources(');
const fnEnd = sheetSrc.indexOf('\n    Rectangle { anchors.fill: parent;', fnStart);
assert.ok(fnStart > 0 && fnEnd > fnStart, 'Could not extract SourceSyncSheet helper functions');

const ctx = vm.createContext({ Theme: themeCtx });
vm.runInContext(sheetSrc.slice(fnStart, fnEnd), ctx);

// Empty / null sources
assert.strictEqual(ctx.normalizedSources(null).length, 0);
assert.strictEqual(ctx.summaryLine([]), 'No sources configured.');

// Sole official verified synced source
const officialSynced = {
  id: 'official',
  name: 'Nactopus Demo Source',
  official: true,
  enabled: true,
  verified: true,
  browse_only: false,
  status: 'synced',
  stale: false,
  package_count: 12,
  last_success: 1735426162,
  last_attempt: 1735426162,
  error: '',
  error_code: ''
};
assert.strictEqual(ctx.sourceRoleLabel(officialSynced), 'OFFICIAL');
assert.strictEqual(ctx.sourceStateLabel(officialSynced), 'Synced');
assert.strictEqual(ctx.sourceHasWarning(officialSynced), false);
assert.ok(ctx.sourceHeaderLine(officialSynced).indexOf('OFFICIAL') >= 0);
assert.ok(ctx.sourceHeaderLine(officialSynced).indexOf('SOLE OFFICIAL') < 0);
assert.ok(ctx.sourceHeaderLine(officialSynced).indexOf('Verified') >= 0);
assert.ok(ctx.sourceTimesLine(officialSynced).indexOf('Last success: 2024-12-28 22:49 UTC') >= 0);
assert.ok(ctx.sourceTimesLine(officialSynced).indexOf('Last attempt: 2024-12-28 22:49 UTC') >= 0);
assert.strictEqual(ctx.sourceDetailLine(officialSynced), '12 packages indexed.');

// Both built-in official sources (main nactopus and removable official showcase)
// are recognized as official in the sync sheet.
const nactopusSynced = {
  id: 'nactopus',
  name: 'Nactopus',
  official: true,
  removable: false,
  enabled: true,
  verified: true,
  browse_only: false,
  status: 'synced',
  stale: false,
  package_count: 3,
  last_success: 1735426162,
  last_attempt: 1735426162,
  error: '',
  error_code: ''
};
assert.strictEqual(ctx.isOfficialSource(nactopusSynced), true);
assert.strictEqual(ctx.isSelfUpdateSource(nactopusSynced), true);
assert.strictEqual(ctx.sourceRoleLabel(nactopusSynced), 'System source');
assert.strictEqual(ctx.sourceTrustLabel(nactopusSynced), 'Store self-updates');
const nactopusHeader = ctx.sourceHeaderLine(nactopusSynced);
assert.ok(nactopusHeader.indexOf('Nactopus  ·  System source  ·  Store self-updates') >= 0);
assert.ok(nactopusHeader.indexOf('Browse-only') < 0);
assert.ok(nactopusHeader.indexOf('0 packages') < 0);
const nactopusDetail = ctx.sourceDetailLine(nactopusSynced);
assert.strictEqual(nactopusDetail.indexOf('packages indexed'), -1);
assert.ok(nactopusDetail.indexOf('Store self-updates') >= 0);
assert.ok(nactopusDetail.indexOf('Browse-only') < 0);

// Built-in store self-update source with no published update uses calm wording.
const nactopusMissing = {
  id: 'nactopus',
  name: 'Nactopus',
  official: true,
  removable: false,
  enabled: true,
  verified: false,
  status: 'error',
  error_code: 'not_found',
  stale: false,
  package_count: 0
};
assert.strictEqual(ctx.isSelfUpdateSource(nactopusMissing), true);
assert.strictEqual(ctx.sourceStateLabel(nactopusMissing), 'No update published yet');
assert.strictEqual(ctx.sourceHasWarning(nactopusMissing), false);
const missingHeader = ctx.sourceHeaderLine(nactopusMissing);
assert.ok(missingHeader.indexOf('System source') >= 0);
assert.ok(missingHeader.indexOf('Store self-updates') >= 0);
assert.ok(missingHeader.indexOf('No update published yet') >= 0);
assert.ok(missingHeader.indexOf('Error') < 0);
assert.ok(missingHeader.indexOf('not_found') < 0);
assert.ok(missingHeader.indexOf('Browse-only') < 0);
const missingDetail = ctx.sourceDetailLine(nactopusMissing);
assert.ok(missingDetail.indexOf('No update published yet') >= 0);
assert.ok(missingDetail.indexOf('Failure') < 0);
assert.ok(missingDetail.indexOf('not_found') < 0);
assert.ok(missingDetail.indexOf('0 packages') < 0);

// Spoofed official flags with non-built-in ids stay community.
const spoofOfficial = {
  id: 'spoof_official',
  name: 'Pretender',
  official: true,
  enabled: true,
  verified: true,
  status: 'synced',
  stale: false,
  package_count: 1
};
assert.strictEqual(ctx.isOfficialSource(spoofOfficial), false);
assert.strictEqual(ctx.sourceRoleLabel(spoofOfficial), 'COMMUNITY');

// Community stale source with failure reason (error_code + http_status)
const communityStale = {
  id: 'community-1',
  name: 'Community Extras',
  official: false,
  enabled: true,
  verified: false,
  browse_only: true,
  status: 'stale',
  stale: true,
  last_success: 1735420000,
  last_attempt: 1735426162,
  error_code: 'http',
  http_status: 503,
  error: 'Service Unavailable'
};
assert.strictEqual(ctx.sourceRoleLabel(communityStale), 'COMMUNITY');
assert.strictEqual(ctx.sourceStateLabel(communityStale), 'Stale');
assert.strictEqual(ctx.sourceHasWarning(communityStale), true);
assert.ok(ctx.sourceHeaderLine(communityStale).indexOf('COMMUNITY') >= 0);
assert.ok(ctx.sourceHeaderLine(communityStale).indexOf('Browse-only') >= 0);
assert.ok(ctx.sourceDetailLine(communityStale).indexOf('Stale cache') >= 0);
assert.ok(ctx.sourceDetailLine(communityStale).indexOf('HTTP 503') >= 0);

// Disabled & never synced community source
const disabledNever = {
  id: 'disabled-repo',
  name: 'Disabled Repo',
  official: false,
  enabled: false,
  verified: false,
  browse_only: true,
  status: 'never',
  stale: false,
  last_success: null,
  last_attempt: null,
  error: '',
  error_code: ''
};
assert.strictEqual(ctx.sourceStateLabel(disabledNever), 'Disabled · Never synced');
assert.strictEqual(ctx.sourceHasWarning(disabledNever), false);
assert.strictEqual(ctx.sourceTimesLine(disabledNever), 'Last success: Never  ·  Last attempt: Never');
assert.ok(ctx.sourceDetailLine(disabledNever).indexOf('Disabled') >= 0);

// Enabled & never synced source
const enabledNever = {
  id: 'new-repo',
  name: 'Fresh Repo',
  official: false,
  enabled: true,
  status: 'never',
  stale: false,
  last_success: null,
  last_attempt: null
};
assert.strictEqual(ctx.sourceStateLabel(enabledNever), 'Never synced');
assert.ok(ctx.sourceDetailLine(enabledNever).indexOf('Never synced yet') >= 0);

// Unsigned trusted third-party source: no verified checkmark, clear unsigned label.
const trustedUnsigned = {
  id: 'unsigned-trusted',
  name: 'Unsigned Trusted',
  official: false,
  enabled: true,
  verified: false,
  unsigned: true,
  trusted_unsigned: true,
  install_allowed: true,
  browse_only: false,
  status: 'synced',
  stale: false,
  last_success: 1735426162,
  last_attempt: 1735426162,
  package_count: 2
};
assert.strictEqual(ctx.sourceRoleLabel(trustedUnsigned), 'COMMUNITY');
assert.strictEqual(ctx.sourceTrustLabel(trustedUnsigned), 'Unsigned');
assert.strictEqual(ctx.sourceHasWarning(trustedUnsigned), false);
assert.ok(ctx.sourceHeaderLine(trustedUnsigned).indexOf('Unsigned') >= 0);
assert.ok(ctx.sourceDetailLine(trustedUnsigned).indexOf('privileged code') >= 0);

// Verified source whose policy disables installs remains verified and says so.
const policyBlocked = {
  id: 'signed-blocked',
  name: 'Signed Blocked',
  official: false,
  enabled: true,
  verified: true,
  unsigned: false,
  trusted_unsigned: false,
  install_allowed: false,
  status: 'synced',
  stale: false,
  package_count: 1
};
assert.strictEqual(ctx.sourceTrustLabel(policyBlocked), 'Verified');
assert.ok(ctx.sourceDetailLine(policyBlocked).indexOf('source policy') >= 0);

// Key changes and bad signatures stay visible failure warnings.
const failure = {
  id: 'failed-sig',
  name: 'Failed Signature',
  official: false,
  enabled: true,
  verified: false,
  install_allowed: false,
  trusted_unsigned: false,
  unsigned: true,
  key_changed: true,
  signature_status: 'invalid',
  error_code: 'key_changed',
  status: 'synced',
  stale: false,
  package_count: 1
};
assert.strictEqual(ctx.sourceTrustLabel(failure), 'Browse-only');
assert.strictEqual(ctx.sourceHasWarning(failure), true);

// Missing self-update feed is never counted as an issue.
assert.strictEqual(ctx.summaryLine([officialSynced, nactopusMissing]), '2 sources  ·  2 official  ·  0 community');
assert.ok(!/issue/i.test(ctx.summaryLine([officialSynced, nactopusMissing])));

// Summary line across mixed sources
const summary = ctx.summaryLine([officialSynced, communityStale, disabledNever]);
assert.strictEqual(summary, '3 sources  ·  1 official  ·  2 community  ·  1 issue  ·  1 disabled');

// Two built-in official sources are both counted as official.
const twoOfficialSummary = ctx.summaryLine([nactopusSynced, officialSynced]);
assert.strictEqual(twoOfficialSummary, '2 sources  ·  2 official  ·  0 community');
assert.ok(twoOfficialSummary.indexOf('sole official') < 0);

console.log('PASS: SourceSyncSheet.qml compliance, interface, and sync detail formatting verified.');
