#!/usr/bin/env bash
# Runs one allow-listed LaraKube CLI verb, keeps stdout (which can hold credentials) out of the
# pod log, and posts the JSON result to a signed callback.
set -euo pipefail
umask 077

fail() { echo "larakube-runner: $1" >&2; exit 64; }

verb="${1:-}"
[ "$#" -gt 0 ] && shift

case "$verb" in
    cloud:create | cloud:init | cloud:destroy | cloud:scale | cloud:ssh-keys:sync | cloud:access:connect | cloud:access:bootstrap | cloud:access:disconnect | cloud:apps:install | cloud:apps:remove | cloud:apps:pause | cloud:apps:resume | cloud:apps:restart | cloud:apps:run | cloud:apps:terminal | cloud:apps:files:list | cloud:apps:files:push | cloud:apps:files:remove | cloud:apps:env | cloud:apps:env:set | cloud:apps:resources | cloud:apps:resources:set | cloud:apps:parts | cloud:apps:logs | cloud:apps:status | cloud:apps:update | cloud:apps:address:add | cloud:apps:address:remove | cloud:apps:move | cloud:apps:transfer | cloud:dns:connect | cloud:dns:disconnect | cloud:dns:tls | cloud:guest:remove | cloud:guest:show | cloud:guest:quota | cloud:apps:handover | cloud:apps:handback | cloud:app:package | cloud:repo:files | cloud:repo:questions | cloud:suite:run | cloud:cluster:tidy | cloud:cluster:tidy:apply | cloud:router:status | cloud:router:update | cloud:repo:create) ;;
    *) fail "verb not allowed: ${verb:-none}" ;;
esac

# The LaraKube CLI sits beside this script: in /usr/local/bin here, and wherever `larakube-runner-export`
# put the two when a job runs them inside another image.
cli="$(dirname "$(readlink -f "$0")")/larakube"
[ -x "$cli" ] || fail "the LaraKube CLI is missing beside this script"

callback_url="${LARAKUBE_CALLBACK_URL:-}"
callback_token="${LARAKUBE_CALLBACK_TOKEN:-}"
[ -n "$callback_token" ] || fail "LARAKUBE_CALLBACK_TOKEN is required"
unset LARAKUBE_CALLBACK_TOKEN

case "$callback_url" in
    https://*) ;;
    http://*.svc.cluster.local:* | http://*.svc.cluster.local/*) ;;
    *) fail "LARAKUBE_CALLBACK_URL must be https, or http inside the cluster" ;;
esac

work="$(mktemp -d /tmp/larakube-job.XXXXXX)"
trap 'rm -rf "$work"' EXIT
cd "$work"

# The LaraKube CLI's global email, as Desktop sets it: Traefik's Let's Encrypt account on a new server.
if [ -n "${LARAKUBE_ADMIN_EMAIL:-}" ]; then
    "$cli" config "--email=$LARAKUBE_ADMIN_EMAIL" > /dev/null 2>&1 || fail "the admin email could not be saved"
fi

if [ "$verb" = "cloud:create" ]; then
    ssh-keygen -q -t ed25519 -N '' -C larakube-provisioning -f "$work/provisioning"
    set -- "$@" "--key=$work/provisioning"
fi

# An existing server: LaraKube Cloud hands over a one-off key in the job's files Secret, mounted
# group-readable. ssh refuses a key others can read, so it is copied here, readable by this user only.
if [ "$verb" = "cloud:init" ]; then
    args=()
    for arg in "$@"; do
        case "$arg" in
            --ssh-key=*)
                src="${arg#--ssh-key=}"
                [ -f "$src" ] || fail "the SSH key for the existing server is missing"
                install -m 600 "$src" "$work/existing-server"
                args+=("--ssh-key=$work/existing-server")
                ;;
            *) args+=("$arg") ;;
        esac
    done
    set -- "${args[@]}"
fi

# The LaraKube CLI marks the stage it is at with a `::step <key>` line in its log. Each is passed on
# to LaraKube Cloud so a progress screen can follow the job. The CLI never holds the callback token,
# so it is sent from here. A step that cannot be delivered is dropped: it never fails or slows a job.
report_step() {
    local body timestamp signature
    body="$(jq -cn --arg step "$1" '{step: $step}')"
    timestamp="$(date +%s)"
    signature="$(printf '%s.%s' "$timestamp" "$body" | openssl dgst -sha256 -hmac "$callback_token" -r | cut -d' ' -f1)"
    curl -fsS --proto '=https,http' --max-time 5 \
        -H 'Content-Type: application/json' \
        -H "X-LaraKube-Timestamp: $timestamp" \
        -H "X-LaraKube-Signature: sha256=$signature" \
        --data-binary "$body" -o /dev/null "${callback_url%/result}/progress" 2> /dev/null || true
}

follow_log() {
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        printf '%s\n' "$line" >&2
        case "$callback_url" in
            */result) [[ "$line" =~ ^::step\ ([a-z]{1,32})$ ]] && report_step "${BASH_REMATCH[1]}" ;;
        esac
    done
    return 0
}

exec 3> >(follow_log)
follow_pid=$!

set +e
"$cli" "$verb" "$@" --json --no-interaction > "$work/stdout" 2>&3
exit_code=$?
set -e

exec 3>&-
# The log ends when every process holding it has. One the LaraKube CLI left behind would hold it until
# the job's time limit, so the rest of the log gets a moment and then the result goes out.
for _ in $(seq 1 150); do
    kill -0 "$follow_pid" 2> /dev/null || break
    sleep 0.1
done
kill "$follow_pid" 2> /dev/null || true
wait "$follow_pid" 2> /dev/null || true

if ! tail -n 1 "$work/stdout" | jq -ce 'type == "object"' > /dev/null 2>&1; then
    # PHP prints the reason it stopped (out of memory, for one) on stdout, which is not shown. Only
    # that one line is passed on: the rest of stdout can hold credentials.
    crash="$(grep -aE '^(PHP )?Fatal error: ' "$work/stdout" | tail -n 1 | sed -E 's/^(PHP )?Fatal error: +//; s/ in (phar:\/\/)?\/.*$//' | cut -c1-200 || true)"
    if [ -n "$crash" ]; then
        echo "larakube-runner: the LaraKube CLI stopped: $crash" >&2
        jq -cn --arg error "The LaraKube CLI stopped before it finished: $crash" '{success: false, error: $error}' > "$work/stdout"
    else
        printf '{"success":false,"error":"The command produced no result."}\n' > "$work/stdout"
    fi
    [ "$exit_code" -ne 0 ] || exit_code=70
fi
tail -n 1 "$work/stdout" > "$work/result.json"

# The admin kubeconfig only exists inside this job, so read access is created before it ends.
# A failure here is reported under `access` because the server itself was still created.
if { [ "$verb" = "cloud:create" ] || [ "$verb" = "cloud:init" ]; } && [ "$exit_code" -eq 0 ] && [ "${LARAKUBE_READ_ACCESS:-}" = "true" ]; then
    context="$(jq -r '.context // empty' "$work/result.json")"
    printf '{"success":false,"error":"Read access could not be set up."}\n' > "$work/access.json"
    if [ -n "$context" ]; then
        set +e
        "$cli" cloud:access:connect "--context=$context" --json --no-interaction > "$work/access.out"
        set -e
        if tail -n 1 "$work/access.out" | jq -ce 'type == "object"' > /dev/null 2>&1; then
            tail -n 1 "$work/access.out" > "$work/access.json"
        fi
    fi
    jq -c --slurpfile access "$work/access.json" '. + {access: $access[0]}' "$work/result.json" > "$work/merged.json"
    mv "$work/merged.json" "$work/result.json"
fi

jq -cn --arg verb "$verb" --argjson exitCode "$exit_code" --slurpfile result "$work/result.json" \
    '{verb: $verb, exitCode: $exitCode, result: $result[0]}' > "$work/body.json"

timestamp="$(date +%s)"
signature="$( { printf '%s.' "$timestamp"; cat "$work/body.json"; } | openssl dgst -sha256 -hmac "$callback_token" -r | cut -d' ' -f1)"

if ! curl -fsS --proto '=https,http' --max-time 30 --retry 5 --retry-all-errors --retry-delay 3 \
    -H 'Content-Type: application/json' \
    -H "X-LaraKube-Timestamp: $timestamp" \
    -H "X-LaraKube-Signature: sha256=$signature" \
    --data-binary "@$work/body.json" -o /dev/null "$callback_url"; then
    echo "larakube-runner: could not deliver the result" >&2
    exit 70
fi

exit "$exit_code"
