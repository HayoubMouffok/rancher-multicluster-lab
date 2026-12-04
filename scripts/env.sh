# shellcheck shell=bash disable=SC2034
# Variables communes du lab
NET=lab
MANAGED=(prod-a prod-b)
# IP du load balancer du cluster rancher sur le réseau Docker du lab.
lb_ip() { docker inspect -f "{{(index .NetworkSettings.Networks \"$NET\").IPAddress}}" k3d-rancher-serverlb; }
# sslip.io résout rancher.<IP>.sslip.io vers <IP> : un vrai nom DNS sans serveur DNS à gérer.
rancher_host() { echo "rancher.$(lb_ip).sslip.io"; }
