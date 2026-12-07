// Execute the real page functions and copy handler against an isolated DOM fixture.
const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const path = require('node:path');
const html = fs.readFileSync(path.join(__dirname, '../interface/index.html'), 'utf8');
let script = html.slice(html.indexOf('<script>') + 8, html.indexOf('</script>'));
script = script.slice(0, script.indexOf('/* ---------------- 主题'));
script += 'window.__test={buildSbm:buildSbm,validateForm:validateForm,regen:regen,syncSub:syncSub,syncOtter:syncOtter,applyCommandText:applyCommandText};})();';
const nodes = new Map();
function element(id) {
  if (!nodes.has(id)) {
    const classes = new Set();
    nodes.set(id, { id, value: '', disabled: false, checked: false, textContent: '', style: {}, listeners: {},
      classList: { toggle: (k, yes) => yes ? classes.add(k) : classes.delete(k), contains: k => classes.has(k) },
      addEventListener(name, f) { this.listeners[name] = f; },
      focus() { this.focused = true; }, setAttribute() {}, getAttribute() { return ''; } });
  }
  return nodes.get(id);
}
let copied = [], confirms = 0, approve = false;
const document = { getElementById: element, addEventListener() {},
  querySelector() { return [...nodes.values()].find(x => x.classList.contains('invalid')) || null; } };
const window = { confirm() { confirms++; return approve; } };
const context = { document, window, URL, Uint8Array, console, navigator: { clipboard: { async writeText(s) { copied.push(s); } } },
  setTimeout() { return 1; }, clearTimeout() {}, btoa: s => Buffer.from(s, 'binary').toString('base64'), encodeURIComponent, unescape };
vm.runInNewContext(script, context, { timeout: 1000 });
const set = (k, v) => { element(k).value = v; element(k).disabled = false; };
set('cmd-form', 'mm'); set('mm-tail', 'ins'); set('vlrt', '443');
set('uuid', 'private-uuid'); set('passwd', "private'password");
set('ws-mode', 'cdn'); set('wspt', '8443'); set('ws_cert_mode', 'custom');
set('ws_cert_content', 'PUBLIC CERT'); set('ws_key_content', 'PRIVATE KEY FIXTURE');
set('sub-mode', 'on'); set('sub-domain', 'https://fixture.example');
set('sub-read-token', 'read_token_fixture_123456789'); set('sub-report-token', 'report_token_fixture_123456789'); set('sub-machine', 'HOST-A');
const preview = window.__test.buildSbm(true), actual = window.__test.buildSbm(false);
for (const secret of ['private-uuid', 'private', Buffer.from('PRIVATE KEY FIXTURE').toString('base64'), 'read_token_fixture_123456789', 'report_token_fixture_123456789']) {
  assert(!preview.includes(secret), `preview leaked ${secret}`);
}
assert(actual.includes('private-uuid'));
assert(actual.includes(Buffer.from('PRIVATE KEY FIXTURE').toString('base64')));
assert(actual.includes("sub_machine='host-a'"));
assert(actual.includes("passwd='private'" + String.fromCharCode(92) + "''password'"));
console.log('ok 1 - preview masks model secrets including encoded PEM; real command retains quoted values');
(async () => {
  await element('copy').listeners.click();
  assert.equal(copied.length, 1); assert.equal(copied[0], actual); assert.equal(confirms, 0);
  console.log('ok 2 - copy obtains the real command without exposing it in preview');
  set('mm-tail', 'rep'); await element('copy').listeners.click();
  assert.equal(confirms, 1); assert.equal(copied.length, 1);
  approve = true; await element('copy').listeners.click();
  assert.equal(confirms, 2); assert.equal(copied.length, 2); assert(copied[1].endsWith('mm rep'));
  console.log('ok 3 - replacement copy requires confirmation and respects cancellation');
  set('vlrt', 'invalid'); window.__test.validateForm();
  await element('copy').listeners.click();
  assert.equal(copied.length, 2); assert(element('vlrt').focused);
  console.log('ok 4 - invalid port prevents copy and receives keyboard focus');
  set('sub-mode', 'substore'); element('sub-shared').checked = true; window.__test.syncSub();
  assert(element('sub-shared').disabled); assert(!element('sub-shared').checked);
  console.log('ok 5 - unsupported shared replacement stays disabled after mode changes');
  set('sub-domain', 'https://store.example'); set('sub-token', 'admin-token'); set('sub-machine', '');
  const optionalMachine = window.__test.buildSbm(true);
  assert(optionalMachine.includes("sub_mode='substore'") && !optionalMachine.includes('sub_machine='));
  set('sub-machine', 'bad.slug');
  assert.equal(window.__test.buildSbm(true), '');
  console.log('ok 6 - Sub-Store machine slug is optional and still validated when supplied');
  set('sub-machine', '');
  set('otpt', '24444'); set('ot-quic-window', ''); window.__test.syncOtter();
  assert(!window.__test.buildSbm(true).includes('ot_quic_window='));
  set('ot-quic-window', 'high');
  assert(window.__test.buildSbm(true).includes("ot_quic_window='high'"));
  set('otpt', ''); window.__test.syncOtter();
  assert(element('ot-quic-window').disabled && !window.__test.buildSbm(true).includes('ot_quic_window='));
  console.log('ok 7 - Otter QUIC window defaults to auto and emits only an explicit choice');
  set('vlrt', '443'); set('otpt', '24445'); set('ot-quic-window', 'high'); window.__test.regen();
  assert(!element('ot-quic-window').disabled);
  assert(element('cmd').value.includes("ot_quic_window='high'"));
  console.log('ok 8 - programmatic Otter port changes refresh the QUIC control during regeneration');
  window.__test.applyCommandText("otpt=24444 ot_quic_window='default' mm ins");
  assert.equal(element('ot-quic-window').value, 'default');
  assert(window.__test.buildSbm(false).includes("ot_quic_window='default'"));
  console.log('ok 9 - command import preserves an explicit Otter window choice');
})().catch(e => { console.error(e); process.exitCode = 1; });
