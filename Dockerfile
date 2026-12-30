# Pinned, not :latest — upstream keeps changing its init scripts (MariaDB is
# now disabled unless MYSQL_HOST=localhost, for one), and a silent rebase
# breaks every deploy of this template at once. Bump deliberately.
FROM ghcr.io/azuracast/azuracast:0.24.4

# The in-app updater needs the sidecar updater container + docker.sock,
# neither of which exists on Railway. Updates happen by redeploying instead.
ENV ENABLE_WEB_UPDATER=false

# Upstream nginx runs `worker_processes auto`, which counts host cores, not the
# container's CPU quota: Railway Metal hosts show 48, so nginx forked 48 workers
# at ~30 MB each — ~1.5 GB idle — and the container was OOM-killed on the Trial
# (1 GB) and Free (0.5 GB) plans before the health check ever passed. The
# config is rendered from this template at boot, so patch the template.
RUN sed -i 's/^worker_processes auto;/worker_processes 2;/' /etc/nginx/nginx.conf.tmpl \
    && grep -q '^worker_processes 2;' /etc/nginx/nginx.conf.tmpl

# AzuraCast 0.24.4 checks user-supplied URLs in a new HTTP middleware
# (filter_local_user_urls, on by default), and it breaks two things:
#  - buildUserUrlClient adds the check to the handler stack every HTTP client
#    shares, so AzuraCast's own calls to localhost (Centrifugo, Icecast) are
#    refused too: live now-playing updates stop and webhooks never go out.
#    Cloning the stack keeps the check on user URLs only.
#  - it pins DNS with zero-padded IPv4 addresses (153.052.255.121), which curl
#    rejects (error 49), so webhooks, relays and remote playlists fail.
# The check itself stays on. Not fixed upstream as of 0.24.4: at each bump, drop
# this once upstream has both fixes. The build fails when the code has changed.
RUN set -e; cd /var/azuracast/www/backend/src/Service; \
    patch_line() { \
        [ "$(grep -cF -- "$2" "$1")" = 1 ] || { echo "$1: expected exactly one: $2"; exit 1; }; \
        OLD="$2" NEW="$3" perl -pi -e 's/\Q$ENV{OLD}\E/$ENV{NEW}/' "$1"; \
        [ "$(grep -cF -- "$3" "$1")" = 1 ] && ! grep -qF -- "$2" "$1" || { echo "$1: patch did not apply: $3"; exit 1; }; \
        php -l "$1"; \
    }; \
    patch_line GuzzleFactory.php \
        '$handler = $config['"'handler'"'] ?? HandlerStack::create();' \
        '$handler = isset($config['"'handler'"']) ? clone $config['"'handler'"'] : HandlerStack::create();'; \
    patch_line Guzzle/UserUrlMiddleware.php \
        ': $ip->humanReadable(false);' \
        ': $ip->humanReadable();'

COPY 00_0_railway_gate.sh /etc/my_init.d/00_0_railway_gate.sh
COPY 00_railway_volumes.sh /etc/my_init.d/00_railway_volumes.sh
COPY 99_railway_fixups.sh /etc/my_init.d/99_railway_fixups.sh
COPY drop-file-cache /usr/local/bin/drop-file-cache
COPY drop-file-cache.conf /etc/supervisor/full.conf.d/drop-file-cache.conf
RUN chmod +x /etc/my_init.d/00_0_railway_gate.sh /etc/my_init.d/00_railway_volumes.sh /etc/my_init.d/99_railway_fixups.sh /usr/local/bin/drop-file-cache
