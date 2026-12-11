import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { UiLayoutPrefs } from '../../../shared/types';
import { normalizeUiPrefs } from '../../../shared/ui-prefs';
import {
  computeLayout,
  DEFAULT_LAYOUT,
  INSPECTOR,
  inspectorFromDrag,
  LIST_MIN,
  RAIL_WIDTH,
  SIDEBAR,
  sidebarFromDrag,
  splitPatch,
} from './layout';

function prefs(patch: Partial<UiLayoutPrefs> = {}): UiLayoutPrefs {
  return { ...DEFAULT_LAYOUT, ...patch };
}

test('narrow widths use the top bar and show the run panel instead of the list', () => {
  const closed = computeLayout(600, prefs(), false);
  assert.equal(closed.narrow, true);
  assert.equal(closed.sidebar, 'none');
  assert.equal(closed.listVisible, true);
  assert.equal(closed.inspector, 'none');

  const open = computeLayout(600, prefs(), true);
  assert.equal(open.inspector, 'narrow');
  assert.equal(open.listVisible, false);
});

test('wide widths put sidebar, list and run panel side by side at the chosen widths', () => {
  const plan = computeLayout(1600, prefs({ sidebar_width: 280, inspector_width: 600 }), true);
  assert.equal(plan.narrow, false);
  assert.equal(plan.sidebar, 'full');
  assert.equal(plan.sidebarWidth, 280);
  assert.equal(plan.inspector, 'split');
  assert.equal(plan.inspectorWidth, 600);
  assert.equal(plan.listVisible, true);
  assert.equal(plan.inspectorMax, 1600 - 280 - LIST_MIN);
  // The sidebar may only grow as far as the list keeps LIST_MIN beside the run panel.
  assert.equal(plan.sidebarMax, SIDEBAR.max);
  assert.equal(computeLayout(1200, prefs({ inspector_width: 600 }), true).sidebarMax, 1200 - LIST_MIN - 600);
});

test('the list hides when it does not fit beside the run panel (side panel case)', () => {
  // About the width of the Antigravity side panel next to a conversation.
  const plan = computeLayout(1006, prefs(), true);
  assert.equal(plan.inspector, 'maximized');
  assert.equal(plan.forcedMaximized, true);
  assert.equal(plan.listVisible, false);
  assert.equal(plan.sidebar, 'full');
  assert.equal(plan.canSplit, true);
  assert.equal(plan.inspectorMax, 1006 - SIDEBAR.default - LIST_MIN);

  // Collapsing the sidebar to the rail gives room for the list again.
  const rail = computeLayout(1006, prefs({ sidebar_collapsed: true }), true);
  assert.equal(rail.sidebar, 'rail');
  assert.equal(rail.sidebarWidth, RAIL_WIDTH);
  assert.equal(rail.inspector, 'split');
  assert.equal(rail.inspectorWidth, INSPECTOR.default);
});

test('splitPatch narrows the run panel so the list fits, and is unavailable when it cannot', () => {
  const p = prefs();
  const plan = computeLayout(1006, p, true);
  const patch = splitPatch(plan, p);
  assert.deepEqual(patch, { inspector_maximized: false, inspector_width: 1006 - SIDEBAR.default - LIST_MIN });
  const after = computeLayout(1006, { ...p, ...patch }, true);
  assert.equal(after.inspector, 'split');
  assert.equal(after.listVisible, true);

  const tight = computeLayout(900, p, true);
  assert.equal(tight.canSplit, false);
  assert.equal(splitPatch(tight, p), null);
});

test('a maximized run panel stays maximized even when the split would fit', () => {
  const plan = computeLayout(1800, prefs({ inspector_maximized: true }), true);
  assert.equal(plan.inspector, 'maximized');
  assert.equal(plan.forcedMaximized, false);
  assert.equal(plan.canSplit, true);
  assert.equal(plan.listVisible, false);
});

test('the list is always shown while no run is open', () => {
  const plan = computeLayout(800, prefs({ inspector_maximized: true }), false);
  assert.equal(plan.inspector, 'none');
  assert.equal(plan.listVisible, true);
});

test('stored widths are clamped to what fits', () => {
  const plan = computeLayout(740, prefs({ sidebar_width: 400 }), false);
  assert.equal(plan.sidebarWidth, 740 - LIST_MIN);
  const tiny = computeLayout(1400, prefs({ sidebar_width: 120, inspector_width: 240 }), true);
  assert.equal(tiny.sidebarWidth, SIDEBAR.min);
  assert.equal(tiny.inspectorWidth, INSPECTOR.min);
});

test('drag helpers clamp, snap the sidebar to the rail and keep its width', () => {
  assert.deepEqual(sidebarFromDrag(100, 400), { sidebar_collapsed: true });
  assert.deepEqual(sidebarFromDrag(170, 400), { sidebar_collapsed: false, sidebar_width: SIDEBAR.min });
  assert.deepEqual(sidebarFromDrag(333.4, 400), { sidebar_collapsed: false, sidebar_width: 333 });
  assert.deepEqual(sidebarFromDrag(900, 360), { sidebar_collapsed: false, sidebar_width: 360 });
  assert.deepEqual(inspectorFromDrag(100, 700), { inspector_width: INSPECTOR.min });
  assert.deepEqual(inspectorFromDrag(1000, 700), { inspector_width: 700 });
});

test('normalizeUiPrefs keeps valid surfaces and drops invalid ones', () => {
  const valid = { sidebar_width: 260, sidebar_collapsed: true, inspector_width: 640, inspector_maximized: false };
  const got = normalizeUiPrefs({
    version: 1,
    layout: {
      aux_pane: valid,
      global: { ...valid, sidebar_width: 5 },
      standalone: { ...valid, inspector_maximized: 'yes' },
      unknown: valid,
    },
  });
  assert.deepEqual(got, { version: 1, layout: { aux_pane: valid } });
  assert.deepEqual(normalizeUiPrefs('garbage'), { version: 1, layout: {} });
  assert.deepEqual(normalizeUiPrefs({ layout: [] }), { version: 1, layout: {} });
});
