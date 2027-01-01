# home

The home server's own services, on `nikolai-server`. Their data is in the host's `/srv/appdata`, whose folders
[server-config](https://github.com/nvor-labs/server-config) makes, but for `devi/data` and `devi-mqtt/data`:
a new host needs those made by hand, for the users 65534 and 1883. A few run as a user of their own, and won't start on a folder it can't write.

| Service | Address | Login |
|---|---|---|
| Pocket ID | `https://id.vorkinn.org` | Passkey |
| Home Assistant | `https://home.vorkinn.org` | Its own, so its phone app works |
| Matrix | `https://matrix.vorkinn.org` | Pocket ID, through the Matrix app's own sign-in |
| Element (Matrix in the browser) | `https://chat.vorkinn.org` | The same |
| GitHub dashboard | `https://github.vorkinn.org` | Tinyauth, then GitHub. `/api/github/webhook` has none, and checks GitHub's signature |
| Devi | `https://devi.vorkinn.org` | Its own, with Pocket ID, so its phone app works |
| NAV jobs | `https://nav-jobs.vorkinn.org/jobs.json` | None: it's public |
| Static sites | `https://<name>.vorkinn.org`, `https://vorkinn.org/lyrics/` | None: they're public |
| Time Machine | `smb://192.168.0.61/TimeMachine` | `timemachine`, and its password in OpenBao |

Tinyauth lets in the members of the Pocket ID group that an address's Ingress names (`ingress.yaml`). `id.vorkinn.org`
and `tauth.vorkinn.org` are permanent: passkeys are bound to the first, and Tinyauth's cookie and Pocket ID's client for
it (callback `https://tauth.vorkinn.org/api/oauth/callback/pocketid`) to the second.

## Static sites

`sites` serves `https://<name>.vorkinn.org` from `/srv/sites/<name>`, for any name no Ingress has. An app's release
workflow copies its build to `/srv/releases/<name>/<commit>` and links the first to it, as the user `deploy`, which
server-config makes. `vorkinn.org` serves the pages in `config/sites`, each a file in `kustomization.yaml` and a mount in
`sites.yaml`.

## Pocket ID

`pocket-id-backup` archives its data at 03:30 each night to `/srv/backups/pocket-id`, and keeps 14 days. It copies the
files while Pocket ID runs. For a copy that's sure to be whole, export one:

```bash
sudo k3s kubectl -n home exec deploy/pocket-id -- /app/pocket-id export --path - > pocket-id-export.zip
```

Copy them off the server too. Neither has the encryption key, without which they're useless: that's in OpenBao, at
`home/pocket-id`.

To restore an archive: set the Deployment's `replicas` to 0 here, empty `/srv/appdata/pocket-id/data`, extract the
archive's `pocket-id` folder into it, make it `65532:65532`'s, and set `replicas` back to 1.

Signing in to OpenBao goes through it. The cluster fetches its secrets without it.

## Matrix

A server for the household, Continuwuity. There are no Matrix passwords, so an app has to support Matrix's OAuth
sign-in, as Element X and Element Web do. The first sign-in makes the account and asks for its ID. The first account ever
made is the admin, who is in the admin room, where `!admin` commands run. A bot without a Pocket ID login gets a token
with `!admin users issue-token`.

Whoever may use its client in Pocket ID can make an account, so that client is limited to a group.

## GitHub dashboard

Its [repository](https://github.com/nvor-labs/github-dashboard) says what it needs. The GitHub App's private key is in
OpenBao as the `.pem` file in base64.

## Devi

The server of the phone app [Devi](https://github.com/nvor-labs/devi), whose README says how it works. Only one may run
at a time. Its data is the phones it notifies and the latest notifications. What it may see and restart on both clusters
is in the main README, under "Devi's access".

Any app in this namespace can send a notification to the phones, and those on the host's network can too:

```bash
wget -qO- --header "Title: Backup failed" --post-data "Disk full" http://devi-notify:8081/notify/backup
```

If it asks a question, the answer comes on `devi-mqtt:1883`, at `devi/notifications/<id>/response`. Neither asks for a
token, so `network-policy.yaml` keeps everything else away from them, Traefik included. Never give either an Ingress or a
port on the host. That file also says how to let another namespace's apps in.

## NAV jobs

`nav-jobs` lists what changed in the last two days among the software jobs in Oslo and Akershus in NAV's [job vacancy
feed](https://navikt.github.io/pam-stilling-feed/), at `https://nav-jobs.vorkinn.org/jobs.json`: the new and edited ads,
and the links of the ones that closed. An ad that isn't there just hasn't changed. It runs at 07:00 each day, and stops
when it's done. What counts as a software job, and the area, are in `config/nav-jobs.py`. To run it now:

```bash
sudo k3s kubectl -n home create job nav-jobs-now --from=cronjob/nav-jobs
```

## Passport watcher

`embassy-watcher` checks the Norwegian Embassy in London's booking site every 5 minutes, and alerts Nikolai's phone when
there are appointments. Its code, and what it looks for, is in home-stack's `passport/`. Each check logs a line:

```bash
sudo k3s kubectl -n home logs deploy/embassy-watcher --tail=20
```

## Time Machine

On a Mac at home: System Settings > General > Time Machine > Add Backup Disk > TimeMachine. If it isn't there, connect
once in Finder, with Go > Connect to Server. Backups are in `/srv/backups/timemachine`, 90 GB at most.
