<?php
// Écritures sur le primaire, lectures sur la réplique.
function db(string $role): PDO {
    $c = require __DIR__ . '/config.php';
    return new PDO("mysql:host={$c[$role]};dbname={$c['db']}", $c['user'], $c['pass'],
        [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, PDO::ATTR_TIMEOUT => 2]);
}
