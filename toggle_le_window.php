#!/usr/local/bin/php -f
<?php
require_once("config.inc");
require_once("functions.inc");
require_once("filter.inc");
require_once("util.inc");

$action = isset($argv[1]) ? strtolower($argv[1]) : '';
if ($action !== 'on' && $action !== 'off') {
    fwrite(STDERR, "Usage: toggle_le_window.php on|off\n");
    exit(2);
}

global $config;
parse_config(true);

$changed = 0;
foreach ($config['filter']['rule'] as $i => $r) {
    if (isset($r['descr']) && strpos($r['descr'], 'LE-CERT-WINDOW') !== false) {
        if ($action === 'on') {
            if (isset($config['filter']['rule'][$i]['disabled'])) {
                unset($config['filter']['rule'][$i]['disabled']);
                $changed++;
            }
        } else {
            if (!isset($config['filter']['rule'][$i]['disabled'])) {
                $config['filter']['rule'][$i]['disabled'] = true;
                $changed++;
            }
        }
    }
}

if ($changed > 0) {
    write_config("LE-CERT-WINDOW rules toggled $action via script");
    filter_configure();
    echo "OK: $changed Regel(n) auf '$action' gesetzt, Filter neu geladen.\n";
} else {
    echo "INFO: Keine Aenderung noetig (bereits '$action').\n";
}
?>
