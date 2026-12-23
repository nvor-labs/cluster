# home

The home server's own services, on `nikolai-server`. Their data is in the host's `/srv/appdata`, whose folders
[server-config](https://github.com/nvor-labs/server-config) makes. A few run as a user of their own, and won't start on
a folder it can't write.

| Service | Address | Login |
|---|---|---|
| Pocket ID | `https://id.vorkinn.org` | Passkey |
| Home Assistant | `https://home.vorkinn.org` | Its own, so its phone app works |
| Matrix | `https://matrix.vorkinn.org` | Pocket ID, through the Matrix app's own sign-in |
| Element (Matrix in the browser) | `https://chat.vorkinn.org` | The same |
| Beszel | `https://beszel.vorkinn.org` | Tinyauth, then as the Beszel user with the same email |
| Time Machine | `smb://192.168.0.61/TimeMachine` | `timemachine`, and its password in OpenBao |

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

## Voice

Whisper turns speech into text and Piper text into speech, for Home Assistant's voice assistant. Home Assistant has each
as a Wyoming Protocol integration, at `127.0.0.1` and port 10300 (Whisper) or 10200 (Piper).

## Time Machine

On a Mac at home: System Settings > General > Time Machine > Add Backup Disk > TimeMachine. If it isn't there, connect
once in Finder, with Go > Connect to Server. Backups are in `/srv/backups/timemachine`, 90 GB at most.
