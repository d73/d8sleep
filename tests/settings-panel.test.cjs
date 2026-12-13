const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../static/app.js'), 'utf8');
const code = source.slice(source.indexOf('function setSettingsOpen('), source.indexOf('// Drawers:'));

test('settings opens downwards and Escape closes it and returns focus', () => {
  let click, keydown, focused = false;
  const panel = { hidden: true };
  const toggle = { setAttribute(name, value) { this[name] = value; },
    addEventListener(_, fn) { click = fn; }, focus() { focused = true; } };
  const ctx = vm.createContext({ $: id => id === 'settings-panel' ? panel : toggle,
    document: { addEventListener(_, fn) { keydown = fn; } } });
  vm.runInContext(code, ctx);
  click();
  assert.equal(panel.hidden, false);
  assert.equal(toggle['aria-expanded'], 'true');
  keydown({ key: 'Escape' });
  assert.equal(panel.hidden, true);
  assert.equal(toggle['aria-expanded'], 'false');
  assert.equal(focused, true);
});

test('settings presents display choices and an idle timeout', () => {
  const html = fs.readFileSync(path.join(__dirname, '../static/index.html'), 'utf8');
  const panel = html.slice(html.indexOf('<section id="settings-panel"'), html.indexOf('</section>', html.indexOf('<section id="settings-panel"')));
  assert.equal((panel.match(/class="settings-row"/g) || []).length, 5);
  assert.match(panel, /id="idle-timeout"/);
  assert.match(panel, /id="unit-off"[^>]*>Off<\/button>.*id="unit-c".*id="unit-f"/);
  assert.match(panel, /id="theme-day"[^>]*aria-label="Day mode"/);
  assert.match(panel, /id="theme-night"[^>]*aria-label="Night mode"/);
});

function idleFixture(api) {
  const elements = {
    'settings-panel': { hidden: true },
    'idle-settings': { hidden: true },
    'idle-timeout': { value: '0', disabled: true },
    'idle-custom': { value: '', focus() { this.focused = true; } },
    'idle-custom-row': { hidden: true },
    'idle-error': { textContent: '' },
  };
  for (const id of ['settings-toggle', 'idle-timeout', 'idle-custom']) {
    elements[id] ??= {};
    elements[id].addEventListener = function (name, handler) { this[name] = handler; };
  }
  elements['settings-toggle'].setAttribute = function (name, value) { this[name] = value; };
  const warnings = [];
  const ctx = vm.createContext({
    $: id => elements[id], api,
    console: { warn(...args) { warnings.push(args); } },
    document: { addEventListener() {} },
  });
  const idleCode = source.slice(source.indexOf('const idleSelect='), source.indexOf('void loadIdle();'));
  vm.runInContext(code + idleCode, ctx);
  elements['settings-toggle'].click();
  assert.equal(elements['settings-panel'].hidden, false);
  assert.equal(elements['idle-settings'].hidden, true);
  assert.equal(elements['idle-custom-row'].hidden, true);
  return { elements, load: ctx.loadIdle, warnings };
}

test('opening Settings keeps idle controls hidden when the idle request fails', async () => {
  const failure = new Error('HTTP 503');
  const { elements, load, warnings } = idleFixture(async () => { throw failure; });
  await load();
  assert.equal(elements['idle-settings'].hidden, true);
  assert.equal(elements['idle-error'].textContent, '');
  assert.equal(warnings[0][1], failure);
});

test('opening managed desktop Settings keeps the LAN idle controls hidden', async () => {
  const { elements, load } = idleFixture(async () => ({ managed: true, readonly: true }));
  await load();
  assert.equal(elements['idle-settings'].hidden, true);
});

test('opening LAN Settings shows a saved timeout and focuses the Custom input', async () => {
  const { elements, load } = idleFixture(async () => ({ minutes: 15, readonly: false }));
  await load();
  const select = elements['idle-timeout'];
  const custom = elements['idle-custom'];
  assert.equal(elements['idle-settings'].hidden, false);
  assert.equal(select.value, '15');
  assert.equal(select.disabled, false);
  assert.equal(elements['idle-custom-row'].hidden, true);
  select.value = 'custom';
  select.change();
  assert.equal(elements['idle-custom-row'].hidden, false);
  assert.equal(custom.focused, true);
});

test('opening Settings keeps idle controls hidden without a complete LAN response', async () => {
  const { elements, load } = idleFixture(async () => ({ readonly: false }));
  await load();
  assert.equal(elements['idle-settings'].hidden, true);
});
