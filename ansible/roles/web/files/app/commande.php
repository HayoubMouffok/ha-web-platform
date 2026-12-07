<?php
// POST : enregistre une commande (primaire MariaDB), la publie dans RabbitMQ et vide le cache Redis.
// GET  : nombre de commandes, lu dans le cache Redis (5 s) ou, à défaut, sur la réplique.
require __DIR__ . '/db.php';
header('Cache-Control: no-store');
header('Content-Type: application/json');
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    db('primary')->prepare('INSERT INTO commandes (serveur) VALUES (?)')->execute([gethostname()]);
    publier(['serveur' => gethostname(), 'quand' => date(DATE_ATOM)]);
    redis()->del('nb_commandes');
    echo json_encode(['ok' => true, 'serveur' => gethostname()]);
} else {
    $r = redis();
    $n = $r->get('nb_commandes');
    $source = 'redis';
    if ($n === false) {
        $n = db('replica')->query('SELECT COUNT(*) FROM commandes')->fetchColumn();
        $r->setex('nb_commandes', 5, $n);
        $source = 'replique';
    }
    echo json_encode(['commandes' => (int) $n, 'source' => $source, 'serveur' => gethostname()]);
}
