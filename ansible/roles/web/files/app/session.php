<?php
// Compteur de visites en session : la session est stockée dans memcached,
// donc partagée entre web1 et web2.
session_start();
$_SESSION['visites'] = ($_SESSION['visites'] ?? 0) + 1;
header('Cache-Control: no-store');
header('Content-Type: application/json');
echo json_encode(['visites' => $_SESSION['visites'], 'serveur' => gethostname()]);
