// Exercises the settings page's JavaScript in jsdom against a fake exec.php.
// Usage: NODE_PATH=<dir with jsdom+jquery> node page.test.js rendered-page.html
const fs = require('fs');
const { JSDOM } = require('jsdom');
const jq = fs.readFileSync(require.resolve('jquery/dist/jquery.js'), 'utf8');
const html = fs.readFileSync(process.argv[2], 'utf8');
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];

let pass = 0, fail = 0;
const ok = (c, m) => { if (c) { pass++; console.log('  PASS  ' + m); } else { fail++; console.log('  FAIL  ' + m); } };

const dom = new JSDOM(html.replace(/<script>[\s\S]*?<\/script>/, ''), { runScripts: 'outside-only', url: 'http://tower.lan/Settings/GrafanaAlloy' });
const w = dom.window;
w.eval(jq);
const $ = w.$;

const posts = [], alerts = [];
const data = {
  status: { ok: true, status: { running: true, pid: 4242, uptime: 3700, installed: '1.23.0', pinned: '1.23.0', array: true, service: 'yes', port: '12345', listen: '127.0.0.1:12345' } },
  secret_status: { ok: true, secrets: { 'loki-password': true, 'loki-token': false, 'metrics-password': false, 'metrics-token': false } },
  sources_get: { ok: true, output: 'nzbget;/mnt/user/appdata/nzbget/nzbget-*.log;apps/nzbget;app=nzbget;.+[.][0-9]+;no;0;yes\nplex;/p/*.log;apps/plex;;;yes;24;no' },
  frag_list: { ok: true, fragments: [{ name: 'a.alloy', state: 'enabled', size: 120 }, { name: '<b>evil</b>.alloy', state: 'disabled', size: 5 }] },
  frag_get: { ok: true, output: '// body of a.alloy' },
  log: { ok: true, output: 'ts=1 level=info msg=hello' },
  update_status: { ok: true, update: { updating: false, last_check: 1798000000, result: 'Alloy v1.23.0 is up to date (latest release v1.23.0).' } },
  update_check: { ok: true, output: 'Update available: v1.24.0 (current v1.23.0), released 9 day(s) ago.' },
};
w.$.getJSON = function (url, d, cb) { const r = data[d.action] || { ok: true, output: '' }; setTimeout(() => cb(r), 0); return { fail() { return this; } }; };
w.$.post = function (url, d, cb) { posts.push(d); setTimeout(() => cb({ ok: true, output: 'OK:' + d.action }), 0); return { fail() { return this; } }; };
w.csrf_token = 'TOKEN123'; w.done = () => {}; w.alert = (m) => alerts.push(m); w.confirm = () => true;
w.open = (u) => { w.__opened = u; };

w.eval(script);

const wait = (ms) => new Promise(r => setTimeout(r, ms));
(async () => {
  await wait(60);
  ok($('#a-state').text() === 'running (PID 4242)', 'status line rendered from status JSON');
  ok($('#a-ver').text().includes('1.23.0'), 'version shown');
  ok($('#a-up').text() === '1h 1m', 'uptime formatted (3700s -> 1h 1m)');
  ok($('#sec-table tr').length === 4, 'four secret rows rendered');
  ok($('#sec-table tr').eq(0).text().includes('set') && !$('#sec-table tr').eq(0).text().includes('not set'), 'set/not-set state shown per secret');
  ok($('#sec-table input[type=password]').length === 4, 'secret inputs are password fields');
  ok($('#src-table tbody tr').length === 2, 'sources table loaded two rows from sources.conf');
  ok($('#src-table tbody tr').eq(0).find('[data-col=path]').val() === '/mnt/user/appdata/nzbget/nzbget-*.log', 'source path populated');
  ok($('#src-table tbody tr').eq(1).find('[data-col=enabled]').val() === 'no', 'source enabled flag populated');
  ok($('#frag-table tbody tr').length === 2, 'fragment list rendered');
  ok($('#frag-table b').length === 0, 'fragment names are inserted as text (no HTML injection)');
  ok($('#alloy-log').text().includes('hello'), 'log viewer filled');

  // sources: edit + add + save -> exact wire format
  $('#src-table tbody tr').eq(0).find('[data-col=drop]').val('12');
  w.srcAdd();
  const last = $('#src-table tbody tr').last();
  last.find('[data-col=name]').val('jelly'); last.find('[data-col=path]').val('/j/*.log'); last.find('[data-col=job]').val('apps/j');
  w.srcSave(); await wait(20);
  const sp = posts.find(p => p.action === 'sources_save');
  ok(!!sp && sp.csrf_token === 'TOKEN123', 'sources_save posted with csrf token');
  const lines = sp.rows.trim().split('\n');
  ok(lines.length === 3, 'three rows posted');
  ok(lines[0] === 'nzbget;/mnt/user/appdata/nzbget/nzbget-*.log;apps/nzbget;app=nzbget;.+[.][0-9]+;no;12;yes', 'edited row serialised in the exact ; format');
  ok(lines[2] === 'jelly;/j/*.log;apps/j;;;no;0;yes', 'new row serialised with defaults');
  // a ';' in a field must be refused client-side
  $('#src-table tbody tr').last().find('[data-col=labels]').val('a=b;c');
  const before = posts.length; w.srcSave(); await wait(20);
  ok(posts.length === before && $('#src-out').text().includes('";"'), 'semicolon in a field blocks the save');
  // remove button
  $('#src-table tbody tr').last().find('input[value=Remove]').click();
  ok($('#src-table tbody tr').length === 2, 'Remove deletes a row');

  // fragments
  const editBtn = $('#frag-table tbody tr').eq(0).find('input[value=Edit]');
  editBtn.click(); await wait(20);
  ok($('#frag-name').val() === 'a.alloy' && $('#frag-text').val() === '// body of a.alloy', 'Edit loads fragment into the editor');
  $('#frag-text').val('x = 1'); w.fragSave(); await wait(20);
  const fp = posts.find(p => p.action === 'frag_save');
  ok(fp && fp.name === 'a.alloy' && fp.content === 'x = 1' && fp.csrf_token === 'TOKEN123', 'frag_save posts name, content and csrf token');
  $('#frag-table tbody tr').eq(0).find('input[value=Disable]').click(); await wait(20);
  ok(posts.some(p => p.action === 'frag_toggle' && p.name === 'a.alloy'), 'Disable posts frag_toggle');
  $('#frag-table tbody tr').eq(0).find('input[value=Delete]').click(); await wait(20);
  ok(posts.some(p => p.action === 'frag_delete' && p.name === 'a.alloy'), 'Delete posts frag_delete after confirm');
  w.fragNew(); ok($('#frag-text').val().includes('loki.write.default.receiver'), 'New-from-example inserts a working template');

  // secrets
  $('#sec-loki-token').val('s3cr3t'); w.secSave('loki-token'); await wait(20);
  const sec = posts.find(p => p.action === 'secret_set');
  ok(sec && sec.name === 'loki-token' && sec.value === 's3cr3t' && sec.csrf_token === 'TOKEN123', 'secret_set posts name/value/csrf');
  ok($('#sec-loki-token').val() === '', 'secret input is cleared after saving');
  w.secSave('loki-password'); ok(alerts.some(a => /Enter a value/.test(a)), 'empty secret is refused client-side');

  // updates
  ok($('#a-upd').text().includes('up to date'), 'update status line shows the last result');
  w.alloyUpdateNow(); await wait(20);
  ok(posts.some(p => p.action === 'update_now' && p.csrf_token === 'TOKEN123'), 'Update Alloy now posts update_now (after confirm) with csrf token');
  w.alloyView('update_check'); await wait(20);
  ok($('#alloy-out').text().includes('Update available: v1.24.0'), 'Check for Alloy update shows the result');
  data.update_status.update.updating = true; w.alloyUpdStatus(); await wait(20);
  ok($('#a-upd').text() === 'updating now...', 'status shows progress while an update runs');

  // actions + UI link
  w.alloyAct('restart'); await wait(20);
  ok(posts.some(p => p.action === 'restart' && p.csrf_token === 'TOKEN123'), 'Restart posts with csrf token');
  w.alloyUI(); ok(alerts.some(a => /loopback/.test(a)) && !w.__opened, 'Open Alloy UI explains loopback-only instead of opening a dead link');
  data.status.status.listen = '0.0.0.0:12345'; w.alloyStatus(); await wait(20); w.alloyUI();
  ok(w.__opened === 'http://tower.lan:12345/', 'Open Alloy UI opens host:port when listening on the LAN');

  // static form checks
  const f = $('form[action="/update.php"]');
  ok(f.find('input[name="#file"]').val() === 'grafana-alloy/grafana-alloy.cfg', 'form saves to grafana-alloy/grafana-alloy.cfg');
  ok(f.find('input[name="#command"]').val() === '/plugins/grafana-alloy/scripts/apply.sh', 'form runs apply.sh after save');
  ok(f.find('input[type=password]').length === 0, 'no secret field inside the settings form (secrets never reach the .cfg)');
  ok(f.find('input[name="LOKI_USER"]').val() === 'bob"<x>', 'attribute values are escaped and round-trip');
  ok(f.find('select[name="LOKI_AUTH"]').val() === 'basic' && f.find('select[name="SYSTEM_TAIL_FROM_END"]').val() === 'no', 'saved selects pre-selected');
  const names = new Set(f.find('[name]').map((i, e) => e.name).get());
  ['HOST_LABEL_NAME', 'EXTRA_LABELS', 'LOKI_AUTH', 'LOKI_TENANT', 'LOKI_TLS_SKIP_VERIFY', 'LOKI_CA_FILE', 'DOCKER_JOB', 'DOCKER_APP_LABEL', 'DOCKER_IMAGE_LABEL',
   'SYSTEM_EXCLUDE', 'SYSTEM_TAIL_FROM_END', 'METRICS_AUTH', 'METRICS_TENANT', 'HTTP_LISTEN', 'DATA_DIR', 'AUTO_UPDATE', 'AUTO_UPDATE_DELAY_DAYS', 'SITE', 'SELF_METRICS'].forEach(n => ok(names.has(n), 'form has field ' + n));
  console.log(`\nJS RESULT: ${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
})();
