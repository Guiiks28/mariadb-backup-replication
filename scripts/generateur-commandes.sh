#!/bin/bash
# Simule l'activite d'une boutique : une commande toutes les deux secondes.
set -u
while true; do
  mariadb -e "INSERT INTO boutique.commandes (client, montant) VALUES (CONCAT('client-', FLOOR(RAND()*1000)), ROUND(RAND()*500,2));"
  sleep 2
done
