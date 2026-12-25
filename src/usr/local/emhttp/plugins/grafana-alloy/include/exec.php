<?PHP
/* AJAX endpoint for the Grafana Alloy settings page.
 *
 * - Read actions use GET; anything that changes state requires POST
 *   (Unraid's local_prepend.php then enforces the csrf_token).
 * - Only whitelisted rc.grafana-alloy sub-commands are ever executed.
 * - Names are matched against strict patterns and passed with escapeshellarg().
 * - Bodies (fragment text, source table, secret values) go through the child's
 *   stdin, never argv, so they never show up in `ps` or logs.
 */
header('Content-Type: application/json');

const ALLOY_RC   = '/usr/local/emhttp/plugins/grafana-alloy/scripts/rc.grafana-alloy';
const ALLOY_LOG  = '/var/log/grafana-alloy.log';
const FRAG_RE    = '/^[A-Za-z0-9._-]{1,60}\.alloy$/';
const SECRET_RE  = '/^(loki|metrics)-(password|token)$/';

$method = $_SERVER['REQUEST_METHOD'] ?? 'GET';
$in     = $method === 'POST' ? $_POST : $_GET;
$action = $in['action'] ?? '';

$read  = ['status' => 'status --json', 'validate' => 'validate', 'config' => 'config', 'test' => 'test',
          'frag_list' => 'frag-list', 'sources_get' => 'sources-get', 'secret_status' => 'secret-status',
          'update_status' => 'update-status', 'update_check' => 'update-check'];
$write = ['start' => 'start', 'stop' => 'stop', 'restart' => 'restart', 'reload' => 'reload', 'update_now' => 'update-now'];

function alloy_run(string $sub, ?string $stdin = null): array {
  $cmd = escapeshellcmd(ALLOY_RC) . ' ' . $sub . ' 2>&1';
  $spec = [0 => ['pipe', 'r'], 1 => ['pipe', 'w']];
  $p = proc_open($cmd, $spec, $pipes);
  if (!is_resource($p)) return ['ok' => false, 'rc' => -1, 'output' => 'could not run rc script'];
  if ($stdin !== null) fwrite($pipes[0], $stdin);
  fclose($pipes[0]);
  $out = stream_get_contents($pipes[1]);
  fclose($pipes[1]);
  $rc = proc_close($p);
  return ['ok' => $rc === 0, 'rc' => $rc, 'output' => rtrim($out, "\n")];
}

function bad(string $msg) {
  http_response_code(400);
  echo json_encode(['ok' => false, 'output' => $msg]);
  exit;
}

if ($action === 'log' && $method === 'GET') {
  $lines = max(10, min(500, (int)($in['lines'] ?? 80)));
  $out = [];
  exec('tail -n ' . $lines . ' ' . escapeshellarg(ALLOY_LOG) . ' 2>&1', $out);
  echo json_encode(['ok' => true, 'output' => implode("\n", $out)]);

} elseif ($method === 'GET' && isset($read[$action])) {
  $r = alloy_run($read[$action]);
  if ($action === 'status') {
    $st = json_decode($r['output'], true);
    echo json_encode(['ok' => is_array($st), 'status' => $st, 'output' => is_array($st) ? '' : $r['output']]);
  } elseif ($action === 'update_status') {
    $st = json_decode($r['output'], true);
    echo json_encode(['ok' => is_array($st), 'update' => $st]);
  } elseif ($action === 'secret_status') {
    $st = json_decode($r['output'], true);
    echo json_encode(['ok' => is_array($st), 'secrets' => $st]);
  } elseif ($action === 'frag_list') {
    $rows = [];
    foreach (preg_split('/\n/', $r['output'], -1, PREG_SPLIT_NO_EMPTY) as $l) {
      $f = explode("\t", $l);
      if (count($f) === 3) $rows[] = ['name' => $f[0], 'state' => $f[1], 'size' => (int)$f[2]];
    }
    echo json_encode(['ok' => true, 'fragments' => $rows]);
  } else {
    echo json_encode($r);
  }

} elseif ($method === 'GET' && $action === 'frag_get') {
  $n = $in['name'] ?? '';
  if (!preg_match(FRAG_RE, $n)) bad('invalid fragment name');
  echo json_encode(alloy_run('frag-get ' . escapeshellarg($n)));

} elseif ($method === 'POST' && isset($write[$action])) {
  echo json_encode(alloy_run($write[$action]));

} elseif ($method === 'POST' && $action === 'frag_save') {
  $n = $in['name'] ?? '';
  if (!preg_match(FRAG_RE, $n)) bad('invalid fragment name');
  echo json_encode(alloy_run('frag-save ' . escapeshellarg($n), (string)($in['content'] ?? '')));

} elseif ($method === 'POST' && in_array($action, ['frag_delete', 'frag_toggle'], true)) {
  $n = $in['name'] ?? '';
  if (!preg_match(FRAG_RE, $n)) bad('invalid fragment name');
  echo json_encode(alloy_run(str_replace('_', '-', $action) . ' ' . escapeshellarg($n)));

} elseif ($method === 'POST' && $action === 'sources_save') {
  echo json_encode(alloy_run('sources-save', (string)($in['rows'] ?? '')));

} elseif ($method === 'POST' && $action === 'secret_set') {
  $n = $in['name'] ?? '';
  if (!preg_match(SECRET_RE, $n)) bad('invalid secret name');
  echo json_encode(alloy_run('secret-set ' . escapeshellarg($n), (string)($in['value'] ?? '')));

} elseif ($method === 'POST' && $action === 'secret_clear') {
  $n = $in['name'] ?? '';
  if (!preg_match(SECRET_RE, $n)) bad('invalid secret name');
  echo json_encode(alloy_run('secret-clear ' . escapeshellarg($n)));

} else {
  bad('bad request');
}
