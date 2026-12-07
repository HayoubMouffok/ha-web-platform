<?php
header('Cache-Control: public, max-age=60');
?><!doctype html><html lang="fr"><meta charset="utf-8"><title>Boutique</title>
<h1>Boutique de démonstration</h1>
<p>Page servie par <b><?= gethostname() ?></b> et mise en cache par Varnish pendant 60 s.</p>
