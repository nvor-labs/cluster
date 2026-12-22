# cluster

What runs on the k3s cluster. Argo CD applies `main` as soon as it changes, so merging is deploying.

- `root.yaml`: the Argo CD Application that deploys everything in `apps/`. Applied by hand, once.
- `apps/`: one Argo CD Application per app, each naming the folder its manifests are in, or a Helm chart.
- `countdown/`: countdown's manifests, in the namespace `countdown`.

## Secrets

This repository is public, so no secret goes in it. They're in OpenBao
([cloud-stack](https://github.com/nvor-labs/cloud-stack)), and External Secrets makes Kubernetes Secrets of them: each
app's `secrets.yaml` says which. To add one:

1. If the app's role can't read its path yet, add the role to that row of cloud-stack's `openbao/mapping.tsv` and run
   `openbao/configure.sh`.
2. Add an `ExternalSecret` to the app's `secrets.yaml`.
3. Add a throwaway one to the k3s job in `.github/workflows/ci.yml`, which can't log in to OpenBao.

A pod reads a changed Secret when it restarts.
