<?php
// Nombre de commandes indexées dans Elasticsearch par le worker.
require __DIR__ . '/db.php';
header('Cache-Control: no-store');
header('Content-Type: application/json');
$c = conf();
$rep = @file_get_contents("http://{$c['search']}:9200/commandes/_count");
$n = $rep ? json_decode($rep, true)['count'] : 0;
echo json_encode(['indexees' => $n, 'serveur' => gethostname()]);
