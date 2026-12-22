# cluster

What runs on the k3s cluster. Argo CD applies `main` as soon as it changes, so merging is deploying.

- `root.yaml`: the Argo CD Application that deploys everything in `apps/`. Applied by hand, once.
- `apps/`: one Argo CD Application per app, each naming the folder its manifests are in, or a Helm chart.
- `countdown/`: countdown's manifests, in the namespace `countdown`. `kustomization.yaml` has the versions that run.

## Releases

An app's release calls `.github/workflows/bump.yml`, which opens a pull request here moving its versions, and merges it
once the checks pass. To roll back, revert that pull request.

## Secrets

This repository is public, so no secret goes in it. They're in OpenBao
([cloud-stack](https://github.com/nvor-labs/cloud-stack)), and External Secrets makes Kubernetes Secrets of them: each
app's `secrets.yaml` says which. To add one:

1. If the app's role can't read its path yet, add the role to that row of cloud-stack's `openbao/mapping.tsv` and run
   `openbao/configure.sh`.
2. Add an `ExternalSecret` to the app's `secrets.yaml`.

A pod reads a changed Secret when it restarts.
