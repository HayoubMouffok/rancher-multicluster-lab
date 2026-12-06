# Plan de reprise d'activité (PRA) du lab

## Objectifs

| Indicateur | Cible | Comment c'est vérifié |
|---|---|---|
| RPO (perte de données maximale) | 15 min | `Schedule` Velero toutes les 15 min ; le test montre qu'une écriture postérieure à la dernière sauvegarde est perdue |
| RTO (durée de remise en service) | < 10 min | Mesuré à chaque exécution de la CI (rapport du job) |

## Ce qui est sauvegardé

| Élément | Outil | Fréquence | Stockage |
|---|---|---|---|
| Ressources Kubernetes et volumes des applications | Velero (sauvegarde de fichiers kopia via le node-agent) | 15 min, conservé 7 jours | S3 (SeaweedFS) hors des clusters |
| État du cluster prod-a (etcd) | Snapshots etcd de k3s | 6 h, 8 conservés | Nœud serveur (`/var/lib/rancher/k3s/server/db/snapshots`) |
| Configuration Rancher (utilisateurs, clusters, projets) | rancher-backup | À la demande | Volume persistant |
| Manifestes des applications | Git (Fleet) | À chaque commit | GitHub |

Les applications déployées par Fleet sont reconstruites depuis Git : seules leurs données ont besoin de sauvegarde.

## Procédures

### Perte d'une application ou d'un namespace (testé en CI)

```bash
kubectl -n velero get backups                              # dernière sauvegarde « Completed »
kubectl apply -f - <<EOF2
apiVersion: velero.io/v1
kind: Restore
metadata: {name: restauration-<date>, namespace: velero}
spec: {backupName: <sauvegarde>}
EOF2
kubectl -n velero get restore restauration-<date> -w      # attendre « Completed »
kubectl -n pra rollout status deploy/registre             # application prête
```

Contrôle : comparer l'empreinte des données avec celle relevée avant le sinistre.

### Perte du cluster prod-a (non testé en CI)

1. Recréer le cluster, réinstaller Velero avec le même emplacement S3.
2. Restaurer les namespaces applicatifs depuis la dernière sauvegarde Velero.
3. Réimporter le cluster dans Rancher ; Fleet redéploie les applications.

Alternative si les nœuds sont intacts mais etcd corrompu :
`k3s server --cluster-reset --cluster-reset-restore-path=<snapshot>`, puis redémarrage de k3s.

### Perte du serveur Rancher (non testé en CI)

Réinstaller cert-manager, rancher-backup, puis une ressource `Restore` (resources.cattle.io) pointant sur le fichier de sauvegarde, puis Rancher. Les clusters gérés se reconnectent seuls.

## Limites du lab

Un seul site (une machine) : en production, le stockage S3 serait sur un autre site ou un autre fournisseur, chiffré, avec verrouillage des objets (protection contre les rançongiciels), et un exercice de PRA complet serait planifié chaque trimestre.
