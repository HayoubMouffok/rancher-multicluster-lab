# rancher-multicluster-lab

Lab d'exploitation **Kubernetes multi-clusters avec Rancher**, entièrement automatisé et rejoué à chaque modification par GitHub Actions.

- **3 clusters k3s multi-nœuds** (k3d) : `rancher` (gestion, 2 nœuds), `prod-a` et `prod-b` (gérés, 3 nœuds chacun), soit **8 nœuds**.
- **Rancher** installé par Helm (avec cert-manager) sur le cluster de gestion.
- **Import des clusters déclaratif** : objets `provisioning.cattle.io/v1 Cluster` créés avec kubectl, puis manifeste d'enregistrement appliqué sur chaque cluster géré. Aucun clic, aucun appel d'API manuel.
- **GitOps multi-clusters avec Fleet** : une seule `GitRepo` déploie l'application sur tous les clusters `env=prod`.
- **Maintenance de nœud avec Ansible** (`kubernetes.core`) : drain en respectant le PodDisruptionBudget, vérification que l'application reste disponible et qu'aucun de ses pods ne reste sur le nœud, puis remise en service.

```
                  ┌──────────────── cluster rancher (gestion) ────────────────┐
                  │  cert-manager · Rancher · Fleet (GitRepo demo-app)         │
                  └───────────────┬───────────────────────────┬───────────────┘
                  cattle-cluster-agent                cattle-cluster-agent
                  ┌───────────────▼─────────┐  ┌──────────────▼──────────┐
                  │ prod-a (1 serveur + 2)  │  │ prod-b (1 serveur + 2)  │
                  │ app web x3 + PDB        │  │ app web x3 + PDB        │
                  └─────────────────────────┘  └─────────────────────────┘
```

## Étapes (scripts)

| Script | Rôle |
|---|---|
| `scripts/01-clusters.sh` | Crée les 3 clusters ; choisit une version k3s compatible avec le chart Rancher |
| `scripts/02-rancher.sh` | Installe cert-manager et Rancher, vérifie l'URL publique |
| `scripts/03-import.sh` | Importe `prod-a` et `prod-b`, attend qu'ils soient connectés |
| `scripts/04-fleet.sh` | Déploie l'application via Fleet et vérifie le déploiement sur chaque cluster |
| `ansible/node-maintenance.yml` | Maintenance d'un nœud sans interruption de service |
| `scripts/05-pra.sh` | PRA : Velero (S3 SeaweedFS), rancher-backup ; sinistre simulé, restauration, RTO/RPO mesurés ([runbook](docs/PRA.md)) |

L'application (`fleet/demo-app`) est durcie : non root, système de fichiers en lecture seule, Pod Security « restricted », sondes de santé, 3 réplicas répartis sur les nœuds.

## Lancer en local

Prérequis : Docker, k3d, kubectl, Helm, Ansible (`pip install ansible kubernetes`, `ansible-galaxy collection install kubernetes.core`).

```bash
export RANCHER_PASSWORD='un-mot-de-passe-long'
bash scripts/01-clusters.sh && bash scripts/02-rancher.sh
bash scripts/03-import.sh && bash scripts/04-fleet.sh
ansible-playbook ansible/node-maintenance.yml -e context=k3d-prod-a -e node=k3d-prod-a-agent-0
bash scripts/05-pra.sh && bash scripts/06-rancher-backup.sh
```

Interface Rancher : `https://k3d-rancher-serverlb` (ajouter ce nom avec l'IP du load balancer dans `/etc/hosts`).

## Limites

Lab local : certificat auto-signé, clusters k3d sur une seule machine. En production : certificat reconnu, Rancher en haute disponibilité (3 réplicas), clusters sur des machines distinctes, stockage de sauvegarde sur un autre site, montées de version planifiées.
