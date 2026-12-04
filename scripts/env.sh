# shellcheck shell=bash disable=SC2034
# Variables communes du lab
NET=lab
MANAGED=(prod-a prod-b)
# IP du load balancer du cluster rancher sur le réseau Docker du lab.
lb_ip() { docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").IPAddress}}" k3d-rancher-serverlb; }
# Nom du load balancer du cluster rancher : k3d l'inscrit dans le CoreDNS de chaque cluster du réseau,
# donc les clusters gérés le résolvent sans DNS externe. Depuis la machine hôte : curl --resolve.
rancher_host() { echo "k3d-rancher-serverlb"; }
