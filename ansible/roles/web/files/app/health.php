<?php
// Sonde de santé : le serveur web répond et joint la base primaire.
require __DIR__ . '/db.php';
header('Cache-Control: no-store');
try { db('primary')->query('SELECT 1'); echo 'OK'; }
catch (Throwable $e) { http_response_code(503); echo 'KO'; }
