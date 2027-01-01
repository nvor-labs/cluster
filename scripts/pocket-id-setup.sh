#!/usr/bin/env bash
# Sets up one environment's Pocket ID for the tokens between countdown's pods (countdown/oauth), through its admin API:
#
# - the APIs "Countdown devices" and "Countdown internal", whose addresses are what a token is for (its audience);
# - a client for each of the six providers that ask the server's internal API, and one for the server. None has a
#   secret: each proves who it is with the token of its pod's ServiceAccount, which Pocket ID checks against the
#   cluster's public keys, given here, so it never has to ask the cluster for them;
# - each provider's client may use "Countdown internal" as itself, and the server's may use Pocket ID's own API as
#   itself, to make clients, let them use an API and read users;
# - with --devi-jwks, for production only, a client for Devi (home/devi.yaml), which runs on the home server's cluster
#   and asks production's server. It has no secret either: this Pocket ID checks the token of Devi's ServiceAccount
#   against that cluster's public keys, which it takes for that one ServiceAccount and nothing else. Devi's client may
#   use "Countdown devices" as itself. Without the option, a client `devi` is left as it is.
#
# For the home server's Pocket ID (home), which signs in people and OpenBao, it does one thing only: a client for
# Devi's investigations (investigator/), known by the ServiceAccount of their pods in the same way, which may use the API
# "Devi" as itself with devi:read and nothing else. That API has to be there, as Devi's README says.
#
# Run by hand, by an admin, never in CI. It is safe to run again: what is there already is left or put right, and
# nothing is made twice. Run it again when the cluster's keys change, with the new ones.
#
#   POCKET_ID_API_KEY=... scripts/pocket-id-setup.sh [--dry-run] [--issuer <url>]
#       [--devi-jwks <file> [--devi-issuer <url>]] <dev|prod|home> <jwks file>
#
# POCKET_ID_API_KEY is an API key of an admin of that Pocket ID with the scopes clients:read, clients:write, apis:read,
# apis:write and admin-access:write (the last is what it takes to let a client use Pocket ID's own API, or to change
# one that may, which for home it isn't). It is read from the environment only, sent to that Pocket ID only, and never
# printed.
#
# The JWKS file has the public keys the cluster signs its ServiceAccounts' tokens with, as the cluster gives them:
#   sudo k3s kubectl get --raw /openid/v1/jwks
# Dev's is scripts/jwks/dev.json, and production's scripts/jwks/prod.json. Home is on the same cluster as dev.
#
# --issuer is who the cluster says signed those tokens, where it isn't k3s's own default, which both clusters have:
#   sudo k3s kubectl get --raw /.well-known/openid-configuration
#
# --devi-jwks is the JWKS file of the cluster Devi runs on. That is the home server's, which is dev's:
# scripts/jwks/dev.json. --devi-issuer is who that cluster says signed its tokens, where it isn't k3s's default. That
# both clusters say the same is no matter: each client's tokens are checked against the keys given for it alone.
#
# --dry-run sends nothing and needs no key: it prints each call the script can make, and when it makes it.
#
# Needs curl and jq.

# Never traced: a trace would print the key.
set +x
set -euo pipefail

# Pocket ID's own API always has this ID (BuiltInAPIID in its source).
readonly OWN_API=00000000-0000-0000-0000-000000000000
# What the server's client may do there: make and delete clients, see and replace their secrets, find an API and let them
# use it, and read users. A write permission doesn't include reading.
readonly OWN_API_PERMISSIONS='["clients:read", "clients:write", "apis:read", "apis:write", "users:read"]'
readonly NAMESPACE=countdown
# Who Devi's tokens say it is: its ServiceAccount, on the cluster it runs on (home/devi-access.yaml).
readonly DEVI_SUBJECT=system:serviceaccount:home:devi
# Who the pods of Devi's investigations are (investigator/devi-access.yaml).
readonly INVESTIGATOR_SUBJECT=system:serviceaccount:investigator:investigator
# What the API "Devi" is for: MCP_RESOURCE in home/devi.yaml.
readonly DEVI_RESOURCE=https://devi.vorkinn.org/mcp
# Who a k3s cluster says signed its tokens, unless it is told otherwise.
readonly DEFAULT_ISSUER=https://kubernetes.default.svc.cluster.local

usage() {
  sed -n '2,/^$/{ /^$/d; s/^# \{0,1\}//; p; }' "$0" >&2
  exit "${1-2}"
}

die() {
  echo "$*" >&2
  exit 1
}

dry_run=false
issuer=$DEFAULT_ISSUER
devi=false
devi_jwks=
devi_issuer=
environment=
jwks=
while [ $# -gt 0 ]; do
  case $1 in
    --dry-run) dry_run=true ;;
    --issuer)
      [ $# -ge 2 ] || usage
      issuer=$2
      shift
      ;;
    --devi-jwks)
      [ $# -ge 2 ] || usage
      devi=true
      devi_jwks=$2
      shift
      ;;
    --devi-issuer)
      [ $# -ge 2 ] || usage
      devi_issuer=$2
      shift
      ;;
    -h | --help) usage 0 ;;
    -*) usage ;;
    *)
      if [ -z "$environment" ]; then
        environment=$1
      elif [ -z "$jwks" ]; then
        jwks=$1
      else
        usage
      fi
      ;;
  esac
  shift
done
if [ -z "$environment" ] || [ -z "$jwks" ]; then
  usage
fi

case $environment in
  dev) domain=countdown.build ;;
  prod) domain=countdown.run ;;
  home) domain=vorkinn.org ;;
  *) usage ;;
esac
if $devi && [ "$environment" != prod ]; then
  die "--devi-jwks is for prod only: Devi asks production's server and no other"
fi
if ! $devi && [ -n "$devi_issuer" ]; then
  die "--devi-issuer needs --devi-jwks"
fi
devi_issuer=${devi_issuer:-$DEFAULT_ISSUER}
# The only place the key goes.
readonly POCKET_ID=https://id.$domain
readonly ADMIN_API=$POCKET_ID/api/admin
readonly DEVICE_AUDIENCE=https://api.$domain
readonly INTERNAL_AUDIENCE=https://internal.$domain

for tool in curl jq; do
  command -v "$tool" > /dev/null || die "$tool isn't installed"
done

# Prints a cluster's keys, as a JSON array. Each needs a key ID, by which Pocket ID picks the one that signed a token,
# and none may have its private part: that never leaves the cluster.
public_keys() { # <jwks file>
  [ -r "$1" ] || die "Can't read the JWKS file $1"
  jq --compact-output '
    if type != "object" or (.keys | type) != "array" or (.keys | length) == 0
    then error("it has no keys") else .keys end
    | map(
        if (.kid // "") == "" then error("a key has no kid")
        elif has("d") or has("p") or has("q") or has("dp") or has("dq") or has("qi") or has("oth") or has("k")
        then error("the key \(.kid) has its private part")
        else . end
      )' "$1" || die "$1 isn't a JWKS of public keys"
}

keys=$(public_keys "$jwks") || exit 1
devi_keys='[]'
if $devi; then
  devi_keys=$(public_keys "$devi_jwks") || exit 1
  # Devi's cluster is another than this Pocket ID's, so a key of both means the wrong file. Pocket ID would then take
  # this cluster's tokens for Devi's, and never Devi's own.
  shared=$(jq --null-input --raw-output --argjson own "$keys" --argjson devi "$devi_keys" \
    '[$devi[].kid] - ([$devi[].kid] - [$own[].kid]) | join(", ")')
  [ -z "$shared" ] || die "$devi_jwks has a key of $jwks ($shared): Devi's are the keys of the cluster it runs on"
fi

if ! $dry_run; then
  [ -n "${POCKET_ID_API_KEY-}" ] || die "POCKET_ID_API_KEY isn't set"
  case $POCKET_ID_API_KEY in
    *[[:space:]]*) die "POCKET_ID_API_KEY has a space or a line break in it" ;;
  esac
fi

# Sends one request to the admin API and sets `status` and `answer`. The key reaches curl on its standard input, so
# that it isn't among the arguments, which every process on the machine can read. The body has nothing secret in it.
# https only, and no redirect is followed, so the key goes nowhere else.
call() { # <method> <path> [<body>]
  local method=$1 path=$2 body=${3-} response
  local options=(--silent --show-error --proto '=https' --max-time 30 --request "$method" --header @-)
  if [ -n "$body" ]; then
    options+=(--header 'Content-Type: application/json' --data "$body")
  fi
  response=$(curl "${options[@]}" --write-out '\n%{http_code}' "$ADMIN_API$path" <<< "X-API-Key: $POCKET_ID_API_KEY") ||
    die "$method $ADMIN_API$path: no answer"
  status=${response##*$'\n'}
  answer=${response%$'\n'*}
}

# Says why a call didn't do what it was for, and stops. Only an error's body is shown: a call that went through can
# answer with a secret Pocket ID has just made.
refused() { # <what the call was for>
  echo "Couldn't $1: Pocket ID answered $status" >&2
  case $status in
    4* | 5*)
      jq --raw-output '"\(.code // "") \(.detail // .title // "")"' <<< "$answer" >&2 2> /dev/null ||
        printf '%.2000s\n' "$answer" >&2
      ;;
  esac
  exit 1
}

# Prints a call a dry run doesn't make.
show() { # <method> <path> <when it is made> [<body>]
  printf '\n%s %s\n  %s\n' "$1" "$ADMIN_API$2" "$3"
  if [ -n "${4-}" ]; then
    jq . <<< "$4"
  fi
}

# Sets `apis` to every API this Pocket ID has, with their permissions. It lists 100 at most at a time.
list_apis() {
  local page=1 pages=1
  apis='[]'
  if $dry_run; then
    show GET "/apis?pagination[page]=1&pagination[limit]=100" "First, and each further page there is."
    return
  fi
  while [ "$page" -le "$pages" ]; do
    call GET "/apis?pagination%5Bpage%5D=$page&pagination%5Blimit%5D=100"
    [ "$status" = 200 ] || refused "list the APIs"
    apis=$(jq --compact-output --argjson found "$apis" '$found + .data' <<< "$answer")
    pages=$(jq --raw-output '.pagination.totalPages' <<< "$answer")
    case $pages in
      '' | *[!0-9]*) die "Couldn't list the APIs: the answer doesn't say how many pages there are" ;;
    esac
    page=$((page + 1))
  done
}

# Prints the ID of the API with this resource, or nothing if there is none.
api_with() { # <resource>
  jq --raw-output --arg resource "$1" 'map(select(.resource == $resource)) | first | .id // empty' <<< "$apis"
}

# Prints the IDs of an API's permissions, which the list of APIs has, as a JSON array.
permission_ids() { # <API's ID> <the permissions, a JSON array>
  if $dry_run; then
    jq --compact-output 'map("<the ID of \(.)>")' <<< "$2"
    return
  fi
  jq --compact-output --arg id "$1" --argjson keys "$2" '
    (map(select(.id == $id)) | first) as $api
    | if $api == null then error("this Pocket ID lists no API \($id)") else . end
    | [
        $keys[] as $key
        | ($api.permissions // [] | map(select(.key == $key)) | first | .id)
          // error("the API \($api.name) has no permission \($key)")
      ]' <<< "$apis"
}

# Makes the API with this resource unless there is one, and sets `api_id` to its ID. One that is there keeps its name.
ensure_api() { # <name> <resource>
  local name=$1 resource=$2 body
  body=$(jq --null-input --compact-output --arg name "$name" --arg resource "$resource" \
    '{name: $name, resource: $resource}')
  if $dry_run; then
    show POST /apis "Unless the list has an API with this resource." "$body"
    api_id="<the ID of $name>"
    return
  fi
  api_id=$(api_with "$resource")
  if [ -n "$api_id" ]; then
    echo "API $name ($resource): there already"
    return
  fi
  call POST /apis "$body"
  [ "$status" = 201 ] || refused "make the API $name"
  api_id=$(jq --raw-output '.id' <<< "$answer")
  echo "API $name ($resource): made"
}

# Makes the client, or puts the one that is there right: not public, and known by the tokens of one ServiceAccount,
# signed with one cluster's keys, and by no other's. The token's audience is this Pocket ID's address, which is what
# the pods' tokens are made out to. Replay protection is off, as the kubelet gives a pod the same token for most of an
# hour.
#
# A secret that a client already has is left, as something may use it, but it is said: with one, the client is known
# by that too.
ensure_client() { # <client ID> <name> <who its tokens say it is> <who signed them> <the signer's keys, a JSON array>
  local id=$1 name=$2 subject=$3 body secret secrets
  body=$(jq --null-input --compact-output --arg id "$id" --arg name "$name" --arg issuer "$4" \
    --arg subject "$subject" --arg audience "$POCKET_ID" --argjson keys "$5" '{
      id: $id,
      name: $name,
      isPublic: false,
      credentials: {
        federatedIdentities: [
          {issuer: $issuer, subject: $subject, audience: $audience, publicKeys: $keys, replayProtection: false}
        ]
      }
    }')
  if $dry_run; then
    show GET "/clients/$id" "To see whether the client is there."
    show POST /clients "If it isn't (404)." "$body"
    show DELETE "/clients/$id/secrets/<its ID>" "If Pocket ID gave the new client a secret by itself. It isn't shown."
    show PATCH "/clients/$id" "If it is (200), with the same body but for its id. The rest of it stays, a secret too."
    return
  fi
  call GET "/clients/$id"
  case $status in
    200)
      secrets=$(jq --raw-output '.credentials.secrets // [] | length' <<< "$answer" 2> /dev/null) ||
        refused "read the client $id"
      call PATCH "/clients/$id" "$(jq --compact-output 'del(.id)' <<< "$body")"
      [ "$status" = 200 ] || refused "put the client $id right"
      echo "Client $id: there already, put right, as $subject"
      if [ "$secrets" != 0 ]; then
        echo "  It has $secrets secret(s) too, which this leaves: delete them in Pocket ID if nothing uses them" >&2
      fi
      ;;
    404)
      call POST /clients "$body"
      [ "$status" = 201 ] || refused "make the client $id"
      # Pocket ID can be set to give every new client a secret. This client has no use for one, and nobody has seen
      # it, so it goes.
      secret=$(jq --raw-output '.createdSecret.id // empty' <<< "$answer")
      answer=
      if [ -n "$secret" ]; then
        call DELETE "/clients/$id/secrets/$secret"
        [ "$status" = 204 ] || refused "delete the secret Pocket ID made for the client $id"
      fi
      echo "Client $id: made, as $subject"
      ;;
    *) refused "look for the client $id" ;;
  esac
}

# Lets a client use an API as itself, with these of its permissions and no others. It replaces what the client had on
# that API, and leaves what it has on any other.
allow() { # <API's ID> <API's name> <client ID> <permission IDs, a JSON array>
  local body
  body=$(jq --null-input --compact-output --argjson permissions "$4" '{
      clientAccess: true,
      userDelegatedAccess: false,
      clientPermissionIds: $permissions,
      userDelegatedPermissionIds: []
    }')
  if $dry_run; then
    show PUT "/apis/$1/clients/$3" "Always: it says what the client may do with $2, whatever it could before." "$body"
    return
  fi
  call PUT "/apis/$1/clients/$3" "$body"
  [ "$status" = 200 ] || refused "let the client $3 use $2"
  echo "  may use $2 as itself"
}

# A provider, by the name the server's internal API knows it by, and the ServiceAccount its pod runs as.
provider() { # <provider> <ServiceAccount>
  ensure_client "countdown-provider-$1" "Countdown provider: $1" "system:serviceaccount:$NAMESPACE:$2" "$issuer" \
    "$keys"
  allow "$internal_api" "Countdown internal" "countdown-provider-$1" '[]'
}

if $dry_run; then
  echo "Dry run for $environment: nothing is sent. These are the calls, each with the key in the header X-API-Key."
else
  echo "Pocket ID at $POCKET_ID ($environment)"
fi

list_apis

if [ "$environment" = home ]; then
  devi_api=$(api_with "$DEVI_RESOURCE")
  $dry_run && devi_api="<the ID of Devi>"
  [ -n "$devi_api" ] || die "There is no API for $DEVI_RESOURCE: make it first, as Devi's README says"
  permissions=$(permission_ids "$devi_api" '["devi:read"]') || die "Couldn't find the permission to read from Devi"
  ensure_client investigator "Devi's investigations" "$INVESTIGATOR_SUBJECT" "$issuer" "$keys"
  allow "$devi_api" Devi investigator "$permissions"
  $dry_run || printf '  with devi:read\nDone.\n'
  exit
fi

# The server's permissions on Pocket ID's own API. Looked up before anything is made, so that a Pocket ID without them
# is left as it was.
permissions=$(permission_ids "$OWN_API" "$OWN_API_PERMISSIONS") ||
  die "Couldn't find the permissions for the server's client"

# A screen's token is for the first, as Devi's is, and a provider's for the second. The server lets each screen's
# client use the first when it makes it.
ensure_api "Countdown devices" "$DEVICE_AUDIENCE"
devices_api=$api_id
ensure_api "Countdown internal" "$INTERNAL_AUDIENCE"
internal_api=$api_id

provider glow provider-glow
provider nrk provider-nrk
provider developer provider-developer
provider parcel provider-parcel
provider music provider-music
provider bikes-map bikes-map-provider

ensure_client countdown-server "Countdown server" "system:serviceaccount:$NAMESPACE:countdown-server" "$issuer" "$keys"
allow "$OWN_API" "Pocket ID's own API" countdown-server "$permissions"
$dry_run || echo "  with $(jq --raw-output 'join(", ")' <<< "$OWN_API_PERMISSIONS")"

# Devi, on its own cluster, with that cluster's keys. The server knows its client by this ID (OAUTH_DEVI_CLIENT_ID in
# prod/countdown/oauth), as Devi does (COUNTDOWN_OAUTH_CLIENT_ID in home/devi.yaml).
if $devi; then
  ensure_client devi Devi "$DEVI_SUBJECT" "$devi_issuer" "$devi_keys"
  allow "$devices_api" "Countdown devices" devi '[]'
fi

$dry_run || echo "Done."
