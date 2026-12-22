# cluster

What runs on the k3s cluster. Argo CD applies `main` as soon as it changes, so merging is deploying.

- `root.yaml`: the Argo CD Application that deploys everything in `apps/`. Applied by hand, once.
- `apps/`: one Argo CD Application per app, each naming the folder its manifests are in.
- `countdown/`: countdown's manifests, in the namespace `countdown`.

## Secrets

This repository is public, so no secret goes in it. Create these on the cluster by hand:

| Namespace | Secret | Keys |
|---|---|---|
| `countdown` | `redis` | `REDIS_PASSWORD` |
