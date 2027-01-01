# investigator

Where Claude looks into an alert for [Devi](https://github.com/nvor-labs/devi). Devi starts a Kubernetes Job in this
namespace, whose pod runs `claude -p` once, and sends its report to the phone. Claude has Devi's own MCP tools to look
with and no others, and can't change anything. It suggests a fix, which nothing carries out. Devi's README says how an
investigation is started and what it's limited to.

It's off, and then this folder runs nothing. What's in it:

- `namespace.yaml`: the namespace, where no pod gets more rights than an app needs, and a quota: one pod at a time, and
  five jobs a day.
- `devi-access.yaml`: what Devi may do here. It can do nothing in any other namespace.
- `pod.yaml`: who the pod is, and its settings.
- `network-policy.yaml`: the pod reaches DNS, Devi's MCP server, Pocket ID and Anthropic's API, and nothing reaches it.
- `secrets.yaml`: Claude's key and what the image is pulled with. Deployed only while it's on.

## Turning it on

On a computer that has `bao` and is signed in to it:

1. In the [Claude Console](https://platform.claude.com), make a workspace for this alone, give it a monthly spend limit,
   and make an API key in it. Copy the key, and put it in OpenBao:

   ```bash
   pbpaste | tr -d '\n' | bao kv put secret/devi/claude api_key=-
   ```

   It has to be an API key: the pod runs Claude Code with `--bare`, which doesn't take a token from `claude setup-token`.
   Its use is paid for in the Console, apart from a Claude subscription.
2. On GitHub, make a personal access token (classic) with the scope `read:packages` and no other, as the image is
   private and its registry takes no fine-grained ones. Copy it, and put it in OpenBao:

   ```bash
   pbpaste | tr -d '\n' | bao kv put secret/devi/ghcr token=-
   ```

3. In [cloud-stack](https://github.com/nvor-labs/cloud-stack), let this namespace read those two, and run
   `openbao/configure.sh`. In `openbao/roles.json`:

   ```json
   "k3s-investigator": {
     "service_account": "investigator/openbao"
   },
   ```

   In `openbao/mapping.tsv`, with tabs between the columns:

   ```
   devi/claude	api_key	k3s-investigator
   devi/ghcr	token	k3s-investigator
   ```

4. In [Pocket ID](https://id.vorkinn.org), make an API key with the scopes `clients:read`, `clients:write`, `apis:read`
   and `apis:write`. With it, make the client the pod signs in as, which may only read from Devi. Delete the key after.

   ```bash
   POCKET_ID_API_KEY=... scripts/pocket-id-setup.sh home scripts/jwks/dev.json
   ```

5. Once Devi runs a release that has investigations, change two files here in one pull request, and merge it: add
   `secrets.yaml` to the resources in `kustomization.yaml`, and set `INVESTIGATIONS` to `"true"` in `home/devi.yaml`.

To try it, on the server:

```bash
sudo k3s kubectl -n home exec deploy/devi-mqtt -- wget -qO- --post-data '{"title": "A test"}' http://devi-notify:8081/investigations
```

It answers `Looking into it`, and the report or why there is none comes to the phone within 15 minutes. What the pod
asked and what it cost is in its log, for a day:

```bash
sudo k3s kubectl -n investigator logs -l app=investigator --tail=-1
```

## Turning it off

Undo step 5. Nothing starts from then on, and the two Secrets go. To be sure that nothing can be spent, delete the API
key in the Console.
