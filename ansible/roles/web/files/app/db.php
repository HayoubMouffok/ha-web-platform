<?php
// Écritures sur le primaire, lectures sur la réplique.
function db(string $role): PDO {
    $c = require __DIR__ . '/config.php';
    return new PDO("mysql:host={$c[$role]};dbname={$c['db']}", $c['user'], $c['pass'],
        [PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION, PDO::ATTR_TIMEOUT => 2]);
}

function conf(): array { return require __DIR__ . '/config.php'; }

function redis(): Redis {
    $c = conf();
    $r = new Redis();
    $r->connect($c['svc'], 6379, 1.0);
    $r->auth($c['redis_pass']);
    return $r;
}

// Publie la commande dans la file RabbitMQ « commandes » (traitée par le worker).
function publier(array $commande): void {
    $c = conf();
    $cnx = new AMQPConnection(['host' => $c['svc'], 'login' => $c['mq_user'], 'password' => $c['mq_pass']]);
    $cnx->connect();
    $canal = new AMQPChannel($cnx);
    $file = new AMQPQueue($canal);
    $file->setName('commandes');
    $file->setFlags(AMQP_DURABLE);
    $file->declareQueue();
    (new AMQPExchange($canal))->publish(json_encode($commande), 'commandes', AMQP_NOPARAM, ['delivery_mode' => 2]);
    $cnx->disconnect();
}
