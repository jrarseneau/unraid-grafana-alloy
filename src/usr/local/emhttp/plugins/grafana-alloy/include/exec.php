<?PHP
/* AJAX endpoint for the Grafana Alloy settings page.
 * Read actions use GET; anything that changes state requires POST
 * (Unraid's local_prepend.php then enforces the csrf_token).
 * Only whitelisted rc.alloy sub-commands are ever executed; no user input
 * reaches a shell.
 */
header('Content-Type: application/json');

const ALLOY_RC  = '/usr/local/emhttp/plugins/grafana-alloy/scripts/rc.grafana-alloy';
const ALLOY_LOG = '/var/log/grafana-alloy.log';

$method = $_SERVER['REQUEST_METHOD'] ?? 'GET';
$action = $method === 'POST' ? ($_POST['action'] ?? '') : ($_GET['action'] ?? '');

$read  = ['status' => 'status --json', 'validate' => 'validate', 'config' => 'config', 'test' => 'test'];
$write = ['start' => 'start', 'stop' => 'stop', 'restart' => 'restart', 'reload' => 'reload'];

function alloy_run(string $sub): array {
  $out = [];
  exec(escapeshellcmd(ALLOY_RC) . ' ' . $sub . ' 2>&1', $out, $rc);
  return ['ok' => $rc === 0, 'rc' => $rc, 'output' => implode("\n", $out)];
}

if ($action === 'log' && $method === 'GET') {
  $lines = max(10, min(500, (int)($_GET['lines'] ?? 80)));
  $out = [];
  exec('tail -n ' . $lines . ' ' . escapeshellarg(ALLOY_LOG) . ' 2>&1', $out);
  echo json_encode(['ok' => true, 'output' => implode("\n", $out)]);
} elseif ($method === 'GET' && isset($read[$action])) {
  $r = alloy_run($read[$action]);
  if ($action === 'status') {
    $st = json_decode($r['output'], true);
    echo json_encode(['ok' => is_array($st), 'status' => $st, 'output' => is_array($st) ? '' : $r['output']]);
  } else {
    echo json_encode($r);
  }
} elseif ($method === 'POST' && isset($write[$action])) {
  echo json_encode(alloy_run($write[$action]));
} else {
  http_response_code(400);
  echo json_encode(['ok' => false, 'output' => 'bad request']);
}
