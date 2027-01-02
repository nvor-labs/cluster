# cluster

What runs on the k3s clusters: the home server's, which the folders below are for, and [production's](#production).
The home server's Argo CD deploys to both. It applies `main` as soon as it changes, so merging is deploying.

- `root.yaml`: the Argo CD Application that deploys everything in `apps/`. Applied by hand, once.
- `apps/`: one Argo CD Application per app, each naming the folder its manifests are in, or a Helm chart.
- `argocd/`: Argo CD's address, https://argocd.vorkinn.org, and the settings added to its own.
- `countdown/`: countdown's manifests, in the namespace `countdown`. `kustomization.yaml` has the versions that run.
  Their data is in the host's `/opt/countdown-server`, whose folders have to exist: nothing starts on an empty one it
  made itself. [Telegraf](#what-the-hosts-and-pods-use) is among them.
- `devices/`: offers the host's devices, for VPNs and transcoding, to the pods that ask for one.
- `dns/`: lets the pods look up the tailnet's names.
- `home/`: the home server's own services, on vorkinn.org, in the namespace `home`: Pocket ID, Home Assistant,
  Matrix, Time Machine, the GitHub dashboard, the NAV jobs list, the passport watcher, the static sites and the DNS
  record.
- `investigator/`: where Claude looks into an alert for Devi, in a job of its own. Its
  [README](investigator/README.md) says how to turn it on and off.
- `logs/`: Fluent Bit, which sends every pod's log to VictoriaLogs, and the host's metrics to VictoriaMetrics. `config/`
  is its own configuration, not manifests.

- `media/`: the [media server](#the-media-server), in the namespace `media`.
- `traefik/`: what Traefik, the way in to all of it, needs besides its chart (`apps/traefik.yaml`).
- `prod/`: production's cluster, below.
- `scripts/`: what is run by hand, not deployed: the setup of Pocket ID for the
  [tokens between the pods](#tokens-between-the-pods).

## Production

Countdown's production runs on a cluster of its own, on its Oracle host (the node `countdown-prod`). The home server's
Argo CD deploys to it over the tailnet, on port 6443. While the home server or the tailnet is down, production keeps
running as it is, but nothing deploys there or is put right.

- `apps/prod.yaml`: the Application for everything in `apps/prod`.
- `apps/prod/`: production's Applications: External Secrets, Traefik, the log collector (`logs/`, unchanged) and
  countdown. They have `prod-` before their name, as the home server's have the same ones. None has a finalizer, so
  deleting a file here leaves what it deployed.
- `prod/access/`: what lets that Argo CD in. It knows this cluster from `argocd/clusters.yaml`.
- `prod/countdown/`: countdown as production runs it, which is `countdown/` with the differences its
  `kustomization.yaml` lists: the addresses on countdown.run, the paths in OpenBao (`secrets.yaml`), the node, no
  viewers and no Matrix. It also has the versions that run there, which are production's own.
- `prod/traefik/`: `traefik/` without the Cloudflare token. Production's Traefik gets a certificate for each address by
  answering Let's Encrypt on port 443.

So a change to `countdown/`, `logs/` or `traefik/` reaches both clusters when it's merged. One that names something of
dev's (an address, a path in OpenBao, the host) needs a line in `prod/countdown/kustomization.yaml` as well, and the
Lint check fails until it has one. A Secret from a path of production's own goes in `prod/countdown/secrets.yaml`, and
the role that reads it in cloud-stack is `k3s-prod-countdown`.

Production's host has one core, so a new version of the providers and renderers rolls out there three at a time, not
all at once: `prod/countdown/kustomization.yaml` puts them in groups, and Argo CD starts a group when the one before is
ready. A provider added to `countdown/` needs a place in a group, and the Lint check fails until it has one too.

## The media server

`media/apps/` is what any media server runs: Jellyfin and Seerr, Sonarr, Radarr, Prowlarr and Bazarr, qBittorrent behind a
VPN, and Homepage as the landing page. `media/` is that with what only the home server has: the addresses, the network
policies, nrk-fetcher and Homepage's tiles.

- **Data:** each app's is in the host's `/srv/appdata/<app>`, and the media in `/srv/media`, which is `/data` in the pods.
  [server-config](https://github.com/nvor-labs/server-config) makes the folders.
- **Logins:** Jellyfin and Seerr have their own, as their phone and TV apps can't get past Tinyauth's. Those two and Homepage
  are open on the home network as well (ports 8096, 5055 and 80). Tinyauth is the only login of the rest.
- **VPN:** qBittorrent and FlareSolverr share a pod with Gluetun, and so its network: nothing in it gets out but through the
  VPN. Its Service is `gluetun`, so that's the host for qBittorrent (port 8080), FlareSolverr (8191) and the HTTP proxy
  (8888) in the other apps' settings.
- **Maintainerr** deletes what has been watched, by `media/apps/config/maintainerr/rules.json`. `configure.py` beside it
  applies that file after every sync, so change the rules there and not in its web page. Its log says what it changed.

## Addresses

An app is served at an address by an Ingress in its folder, which names its Service. Certificates cover any name on
vorkinn.org and countdown.build, so there's nothing to do for those, nor for DNS on vorkinn.org.

To put it behind a login, give the Ingress the middleware `<namespace>-login@kubernetescrd`. On vorkinn.org it needs
annotations with the group that may use it as well, or no one gets in:

```yaml
annotations:
  traefik.ingress.kubernetes.io/router.middlewares: home-login@kubernetescrd
  tinyauth.apps.myapp.oauth.groups: admins
  tinyauth.apps.myapp.oauth.whitelist: /.*/
```

`myapp` is the first part of the address, `myapp.vorkinn.org`. On countdown.build the groups are in
`countdown/login.yaml`.

## Releases

An app's release calls `.github/workflows/bump.yml`, which opens a pull request here moving its versions. Merging it
is the deploy. To roll back, revert it.

## Devi's access

[Devi](https://github.com/nvor-labs/devi) lists what Argo CD runs on both clusters and how it's doing, and restarts it. It
asks the home server's Argo CD by way of Kubernetes' API, where it may do nothing else but start an
[investigation](investigator/README.md). It can't read a Secret, change an app or sync one:

- `home/devi-access.yaml`: the service account `devi`.
- `argocd/`: Argo CD's account `devi`, which may only read the apps and restart them, and the way to it.

Its token doesn't expire. To make it, once Argo CD has applied the above, on a computer that has `bao` and is signed in to
it. It goes straight into OpenBao, and nothing prints it:

```bash
ssh nikolai-server "sudo k3s kubectl -n argocd exec argocd-application-controller-0 -- argocd account generate-token --core --account devi" |
  tr -d '\n' | bao kv put secret/devi/cluster/dev argocd_token=-
```

To take it back, run `argocd account get --core --account devi` in the same place for its ID, and then
`argocd account delete-token --core --account devi <ID>`.

## What the hosts and pods use

On each cluster Telegraf (`countdown/telegraf.yaml`) asks the kubelet and the host every 30 seconds, and sends what they
say to two places:

- Mosquitto, on `v1/hosts/<node>/state`, which Devi reads: the host's memory, swap, CPU, load, pressure and disk, and the
  memory and CPU of each container in its pods, in one retained message. The disk is the one Kubernetes keeps its data
  on.
- VictoriaMetrics, as `kubernetes_pod_container_memory_working_set_bytes` and
  `kubernetes_pod_container_cpu_usage_nanocores`. The host's metrics there are Fluent Bit's (`logs/`), such as
  `node_memory_MemAvailable_bytes`.

Its password for Mosquitto isn't in OpenBao: External Secrets makes one up on each cluster (`mosquitto-telegraf` in
`countdown/secrets.yaml`) and leaves it as it is. To replace it, delete the Secret of that name, and restart Mosquitto
and Telegraf once there's a new one.

It also reads both clusters' logs and metrics, for the assistants that ask it:

- Dev's are on its own cluster, where `countdown/network-policies.yaml` lets in Devi's pod and no other from `home`.
- Production's are at `https://logs.countdown.run/devi` and `https://metrics.countdown.run/devi`
  (`prod/countdown/devi.yaml`). `ingest` asks for the token Devi has for [production's server](#devi), and passes on
  queries only, so nothing there can be written or deleted.

## Countdown's logins

On each cluster `pocket-id-backup` archives the data of countdown's Pocket ID, every user and passkey, at 03:30 each
night to the host's `/opt/countdown-server/backups/pocket-id`, and keeps 14 days. It copies the files while Pocket ID
runs. Copy them off the host too. To take one now:

```bash
sudo k3s kubectl -n countdown exec deploy/pocket-id-backup -- backup
```

To restore one: set the `pocket-id` Deployment's `replicas` to 0 here, empty `/opt/countdown-server/pocket-id/data`,
extract the archive's `pocket-id` folder into it, make it `65532:65532`'s, and set `replicas` back to 1. The encryption key isn't in the archive: that's in OpenBao.

## Tokens between the pods

Countdown's pods that call one another are moving from a secret they all share to tokens from their cluster's Pocket
ID. The five providers that ask the server's internal API, the bikes map's provider and the server each run as a
ServiceAccount of their own, and the kubelet gives each a token for it, made out to Pocket ID. Pocket ID takes that
token as proof of which of its clients the pod is, and gives it a token of its own for an hour. So there is no secret
to keep: a pod is who the cluster says it is.

- `countdown/oauth/`: all of it, with dev's settings. `countdown/kustomization.yaml` names it.
- `prod/countdown/oauth/`: production's settings, which are dev's at its own addresses.
  `prod/countdown/kustomization.yaml` names it.
- `scripts/pocket-id-setup.sh`: makes the clients in an environment's Pocket ID, and the APIs their tokens are for.
  It is run by hand, by an admin, and is safe to run again:

  ```bash
  POCKET_ID_API_KEY=... scripts/pocket-id-setup.sh prod scripts/jwks/prod.json
  ```

  The key is an API key of an admin of that Pocket ID: the script's first lines say which scopes it needs. With
  `--dry-run` it needs no key and sends nothing, and prints the calls it would make.
- `scripts/jwks/`: the public keys each cluster signs its ServiceAccounts' tokens with, which the script gives to
  Pocket ID, as only a ServiceAccount may ask the cluster for them. `dev.json` is dev's and `prod.json` production's:
  `sudo k3s kubectl get --raw /openid/v1/jwks` on a cluster's host prints its own. If a cluster's key ever changes,
  put the new one in its file and run the script again.

The home server's own Pocket ID has one such client, for the pods of [Devi's investigations](investigator/README.md).

Until the server takes tokens only, each pod keeps its old secret and falls back on it.

### Devi

[Devi](https://github.com/nvor-labs/devi) asks production's server for the touchscreens' update channels, and runs on
the home server's cluster, which is dev's. It gets its token the same way, across the two clusters. Its pod has a
token of its ServiceAccount (`system:serviceaccount:home:devi`) made out to production's Pocket ID, and that Pocket ID
has the home cluster's public key for Devi's client, `devi`. So Devi has no secret for this, and nothing in OpenBao.

Production's Pocket ID trusts the home cluster's key for that one client and that one ServiceAccount. Nothing else the
home cluster signs gets a token there: each client's tokens are checked against the keys given for it alone.

The script makes Devi's client only for production, and only when it is given the home cluster's keys:

```bash
POCKET_ID_API_KEY=... scripts/pocket-id-setup.sh --devi-jwks scripts/jwks/dev.json prod scripts/jwks/prod.json
```

If the home cluster's signing key ever changes, Devi's client needs the new one: put it in `scripts/jwks/dev.json` and
run that again. Until then production's Pocket ID turns Devi down.

With its settings for this (`COUNTDOWN_OAUTH_*` in `home/devi.yaml`), Devi asks with such a token only. It doesn't fall
back on the password it used before, so everything else has to be there first, in this order:

1. Production's server runs a release that takes tokens, and production is switched to `oauth`
   (`prod/countdown/kustomization.yaml`), which also tells the server which client is Devi's.
2. The script has been run against production's Pocket ID with `--devi-jwks`.
3. Devi's release that asks with tokens is deployed.
4. Devi gets the settings.

## Secrets

This repository is public, so no secret goes in it. They're in OpenBao
([cloud-stack](https://github.com/nvor-labs/cloud-stack)), and External Secrets makes Kubernetes Secrets of them: each
app's `secrets.yaml` says which. To add one:

1. If the app's role can't read its path yet, add the role to that row of cloud-stack's `openbao/mapping.tsv` and run
   `openbao/configure.sh`.
2. Add an `ExternalSecret` to the app's `secrets.yaml`.

A pod reads a changed Secret when it restarts.
