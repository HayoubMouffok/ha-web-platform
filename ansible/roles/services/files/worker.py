#!/usr/bin/env python3
"""Consomme la file RabbitMQ « commandes » et indexe chaque commande dans Elasticsearch."""
import os
import time
import urllib.request

import pika

ES = os.environ["ES_URL"]
PARAMS = pika.ConnectionParameters(
    host=os.environ["MQ_HOST"],
    credentials=pika.PlainCredentials(os.environ["MQ_USER"], os.environ["MQ_PASS"]),
    heartbeat=30,
)


def indexer(body: bytes) -> None:
    req = urllib.request.Request(f"{ES}/commandes/_doc", data=body, method="POST",
                                 headers={"Content-Type": "application/json"})
    urllib.request.urlopen(req, timeout=5).read()


def recu(ch, methode, _props, body):
    try:
        indexer(body)
        ch.basic_ack(methode.delivery_tag)
    except Exception as e:  # Elasticsearch indisponible : le message reste dans la file
        print("indexation impossible, nouvel essai :", e, flush=True)
        time.sleep(2)
        ch.basic_nack(methode.delivery_tag, requeue=True)


while True:
    try:
        connexion = pika.BlockingConnection(PARAMS)
        canal = connexion.channel()
        canal.queue_declare("commandes", durable=True)
        canal.basic_qos(prefetch_count=10)
        canal.basic_consume("commandes", recu)
        print("worker prêt", flush=True)
        canal.start_consuming()
    except Exception as e:
        print("reconnexion à RabbitMQ :", e, flush=True)
        time.sleep(3)
