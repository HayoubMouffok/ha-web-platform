<?php
// POST : enregistre une commande sur le primaire. GET : compte les commandes sur la réplique.
require __DIR__ . '/db.php';
header('Cache-Control: no-store');
header('Content-Type: application/json');
if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    db('primary')->prepare('INSERT INTO commandes (serveur) VALUES (?)')->execute([gethostname()]);
    echo json_encode(['ok' => true, 'serveur' => gethostname()]);
} else {
    $n = db('replica')->query('SELECT COUNT(*) FROM commandes')->fetchColumn();
    echo json_encode(['commandes' => (int) $n, 'lu_sur' => 'replique', 'serveur' => gethostname()]);
}
