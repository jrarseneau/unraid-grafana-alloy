<?php
// Renders GrafanaAlloy.page (body after the "---" line) to plain HTML with stubbed
// Unraid helpers, so it can be loaded into jsdom. Usage: php render_page.php < page-body.php > page.html
function parse_plugin_cfg($p) {
  return ['SERVICE' => 'yes', 'LOKI_URL' => 'http://loki.lan:3100/loki/api/v1/push', 'LOKI_AUTH' => 'basic',
          'LOKI_USER' => 'bob"<x>', 'METRICS_AUTH' => 'bearer', 'SYSTEM_TAIL_FROM_END' => 'no', 'DOCKER_APP_LABEL' => 'yes'];
}
function mk_option($s, $v, $t, $e = "") {
  return "<option value=\"$v\"" . ($v == $s ? " selected" : "") . ">$t</option>";
}
eval('?>' . stream_get_contents(STDIN));
