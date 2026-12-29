#!/usr/bin/env bash
# Sets up one environment's Pocket ID for the tokens between countdown's pods (countdown/oauth), through its admin API:
#
# - the APIs "Countdown devices" and "Countdown internal", whose addresses are what a token is for (its audience);
# - a client for each of the six providers that ask the server's internal API, and one for the server. None has a
#   secret: each proves who it is with the token of its pod's ServiceAccount, which Pocket ID checks against the
#   cluster's public keys, given here, so it never has to ask the cluster for them;
# - each provider's client may use "Countdown internal" as itself, and the server's may use Pocket ID's own API as
#   itself, to make clients, let them use an API and read users.
#
# Run by hand, by an admin, never in CI. It is safe to run again: what is there already is left or put right, and
# nothing is made twice. Run it again when the cluster's keys change, with the new ones.
#
#   POCKET_ID_API_KEY=... scripts/pocket-id-setup.sh [--dry-run] [--issuer <url>] <dev|prod> <jwks file>
#
# POCKET_ID_API_KEY is an API key of an admin of that Pocket ID with the scopes clients:read, clients:write, apis:read,
# apis:write and admin-access:write (the last is what it takes to let a client use Pocket ID's own API, or to change
# one that may). It is read from the environment only, sent to that Pocket ID only, and never printed.
#
# The JWKS file has the public keys the cluster signs its ServiceAccounts' tokens with, as the cluster gives them:
#   sudo k3s kubectl get --raw /openid/v1/jwks
# Dev's is scripts/jwks/dev.json, and production's scripts/jwks/prod.json.
#
# --issuer is who the cluster says signed those tokens, where it isn't k3s's own default, which both clusters have:
#   sudo k3s kubectl get --raw /.well-known/openid-configuration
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

usage() {
  sed -n '2,/^$/{ /^$/d; s/^# \{0,1\}//; p; }' "$0" >&2
  exit "${1-2}"
}

die() {
  echo "$*" >&2
  exit 1
}

dry_run=false
issuer=https://kubernetes.default.svc.cluster.local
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
  *) usage ;;
esac
# The only place the key goes.
readonly POCKET_ID=https://id.$domain
readonly ADMIN_API=$POCKET_ID/api/admin
readonly DEVICE_AUDIENCE=https://api.$domain
readonly INTERNAL_AUDIENCE=https://internal.$domain

for tool in curl jq; do
  command -v "$tool" > /dev/null || die "$tool isn't installed"
done

# The cluster's keys, as a JSON array. Each needs a key ID, by which Pocket ID picks the one that signed a token, and
# none may have its private part: that never leaves the cluster.
[ -r "$jwks" ] || die "Can't read the JWKS file $jwks"
keys=$(jq --compact-output '
  if type != "object" or (.keys | type) != "array" or (.keys | length) == 0
  then error("it has no keys") else .keys end
  | map(
      if (.kid // "") == "" then error("a key has no kid")
      elif has("d") or has("p") or has("q") or has("dp") or has("dq") or has("qi") or has("oth") or has("k")
      then error("the key \(.kid) has its private part")
      else . end
    )' "$jwks") || die "$jwks isn't a JWKS of public keys"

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
  api_id=$(jq --raw-output --arg resource "$resource" \
    'map(select(.resource == $resource)) | first | .id // empty' <<< "$apis")
  if [ -n "$api_id" ]; then
    echo "API $name ($resource): there already"
    return
  fi
  call POST /apis "$body"
  [ "$status" = 201 ] || refused "make the API $name"
  api_id=$(jq --raw-output '.id' <<< "$answer")
  echo "API $name ($resource): made"
}

# Makes the client, or puts the one that is there right: not public, and known by its ServiceAccount's tokens alone.
# The token's audience is this Pocket ID's address, which is what the pods' tokens are made out to. Replay protection
# is off, as the kubelet gives a pod the same token for most of an hour.
ensure_client() { # <client ID> <name> <ServiceAccount>
  local id=$1 name=$2 account=$3 body secret
  body=$(jq --null-input --compact-output --arg id "$id" --arg name "$name" --arg issuer "$issuer" \
    --arg subject "system:serviceaccount:$NAMESPACE:$account" --arg audience "$POCKET_ID" --argjson keys "$keys" '{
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
    show PATCH "/clients/$id" "If it is (200), with the same body but for its id: only those fields change."
    return
  fi
  call GET "/clients/$id"
  case $status in
    200)
      call PATCH "/clients/$id" "$(jq --compact-output 'del(.id)' <<< "$body")"
      [ "$status" = 200 ] || refused "put the client $id right"
      echo "Client $id: there already, put right, as system:serviceaccount:$NAMESPACE:$account"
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
      echo "Client $id: made, as system:serviceaccount:$NAMESPACE:$account"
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
  ensure_client "countdown-provider-$1" "Countdown provider: $1" "$2"
  allow "$internal_api" "Countdown internal" "countdown-provider-$1" '[]'
}

if $dry_run; then
  echo "Dry run for $environment: nothing is sent. These are the calls, each with the key in the header X-API-Key."
else
  echo "Pocket ID at $POCKET_ID ($environment)"
fi

list_apis

# The server's permissions on Pocket ID's own API go by their IDs, which the list of APIs has. Looked up before
# anything is made, so that a Pocket ID without them is left as it was.
if $dry_run; then
  permissions=$(jq --compact-output 'map("<the ID of \(.)>")' <<< "$OWN_API_PERMISSIONS")
else
  permissions=$(jq --compact-output --arg id "$OWN_API" --argjson keys "$OWN_API_PERMISSIONS" '
    (map(select(.id == $id)) | first) as $api
    | if $api == null then error("this Pocket ID lists no API of its own (\($id))") else . end
    | [
        $keys[] as $key
        | ($api.permissions // [] | map(select(.key == $key)) | first | .id)
          // error("its own API has no permission \($key)")
      ]' <<< "$apis") || die "Couldn't find the permissions for the server's client"
fi

# A screen's token is for the first, and a provider's for the second. The server lets each screen's client use the
# first when it makes it.
ensure_api "Countdown devices" "$DEVICE_AUDIENCE"
ensure_api "Countdown internal" "$INTERNAL_AUDIENCE"
internal_api=$api_id

provider glow provider-glow
provider nrk provider-nrk
provider developer provider-developer
provider parcel provider-parcel
provider music provider-music
provider bikes-map bikes-map-provider

ensure_client countdown-server "Countdown server" countdown-server
allow "$OWN_API" "Pocket ID's own API" countdown-server "$permissions"
$dry_run || echo "  with $(jq --raw-output 'join(", ")' <<< "$OWN_API_PERMISSIONS")"

$dry_run || echo "Done."
