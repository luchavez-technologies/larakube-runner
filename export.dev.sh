#!/bin/sh
# The local-only runner's version of export.sh: the CLI is a source checkout, so the checkout goes
# along and the image it lands in must have PHP (the PHP builder does; the Go and Rust builders do not).
set -eu
target="${1:?usage: larakube-runner-export <folder>}"
cp /usr/local/bin/larakube-runner "$target/"
cp -R /opt/larakube-cli "$target/larakube-cli"
cat > "$target/larakube" <<'WRAPPER'
#!/bin/sh
here="$(dirname "$(readlink -f "$0")")"
export APP_ENV=development LARAVEL_STORAGE_PATH=/tmp/larakube-storage VIEW_COMPILED_PATH=/tmp/larakube-views \
    APP_CONFIG_CACHE=/tmp/larakube-cache/config.php APP_SERVICES_CACHE=/tmp/larakube-cache/services.php \
    APP_PACKAGES_CACHE=/tmp/larakube-cache/packages.php APP_ROUTES_CACHE=/tmp/larakube-cache/routes.php \
    APP_EVENTS_CACHE=/tmp/larakube-cache/events.php
exec php "$here/larakube-cli/larakube" "$@"
WRAPPER
chmod 0755 "$target/larakube"
