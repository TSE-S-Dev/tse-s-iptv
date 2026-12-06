#!/usr/bin/env bash
# TSE-S IPTV App Review server installer.
#
# Installs the TSE-S IPTV test server (an Xtream Codes-compatible provider with generated test
# content) on a Linux machine, for Apple's App Review only.
#
# Docker: if Docker Engine or its Compose plugin is missing, it installs them from Docker's own
# package repository (download.docker.com) on Ubuntu, Debian, Fedora, RHEL, CentOS Stream, Rocky
# and AlmaLinux, and starts the service. A working Docker is left exactly as it is.
#
# Apart from that, it touches nothing else on the machine:
#   - every file lives in one folder (default /opt/tse-s-review)
#   - Docker objects are namespaced under the compose project "tse-s-review"
#     (its own containers, network, volumes and image tag)
#   - it never edits the firewall, cron, users or other containers, and never prunes anything
#   - it refuses to start if a port it needs is already in use
#   - "uninstall" removes exactly what "install" made; add --remove-docker to also remove a
#     Docker that this installer installed (refused if anything else is using it)
#
# Usage:
#   install.sh install                                HTTPS on 80/443 for iptv-review.thesoftwareengineer.cloud
#   install.sh install --domain review.example.com    HTTPS on 80/443 for another name (Let's Encrypt)
#   install.sh install --proxy-port 8090              for a machine whose web server (nginx, Apache) already
#                                                     has 80/443: listens on 127.0.0.1:8090 only, and writes a
#                                                     site config for that web server to use (with certbot)
#   install.sh install --http-port 8090 [--host NAME] plain HTTP on one port (80/443 left alone);
#                                                     --host is the address shown for App Review
#   (--domain NAME works with --proxy-port too)
#       [--user review] [--password ...] [--dir /opt/tse-s-review] [--no-film] [--yes]
#   install.sh status    [--dir ...]   state, address and login
#   install.sh logs      [--dir ...]   follow the server logs
#   install.sh uninstall [--dir ...] [--remove-docker] [--yes]
#
# The certificate comes from Let's Encrypt through Caddy, which renews it on its own: no certbot needed.
#   install.sh install-docker [--yes]  set up Docker only
#
# Running "install" again updates the server and keeps the login unless you pass new values.
set -euo pipefail

PROJECT="tse-s-review"
MARKER=".tse-s-review-install"
DOCKER_MARK=".docker-installed-by-tse-s-review"   # what this installer added: "engine" or "compose"
DOCKER_PACKAGES="docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
APT_KEY="/etc/apt/keyrings/docker.asc" APT_LIST="/etc/apt/sources.list.d/docker.list"
DNF_REPO="/etc/yum.repos.d/docker-ce.repo"
REMOVE_DOCKER=0 DOCKER_ADDED=""
DIR="/opt/tse-s-review"
DEFAULT_DOMAIN="iptv-review.thesoftwareengineer.cloud"
MODE="" DOMAIN="" HTTP_PORT="" PROXY=0 PUBLIC_HOST="" USER_NAME="" PASSWORD="" FETCH_BLENDER="" ASSUME_YES=0

say()  { printf '%s\n' "$*"; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
die()  { printf 'Error: %s\n' "$*" >&2; exit 1; }

usage() { sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit "${1:-0}"; }

confirm() {
    [ "$ASSUME_YES" = 1 ] && return 0
    [ -t 0 ] || die "$1 Pass --yes to confirm when not running interactively."
    printf '%s [y/N] ' "$1"
    read -r reply
    case "$reply" in y|Y|yes|YES) return 0 ;; *) say "Cancelled."; exit 1 ;; esac
}

compose() {
    local files=(-f "$DIR/app/review/compose.yml" -f "$DIR/app/review/compose.$MODE.yml")
    docker compose -p "$PROJECT" --project-directory "$DIR/app/review" "${files[@]}" \
        --env-file "$DIR/review.env" "$@"
}

# Name of the process listening on a port, if ss can tell (needs root to see other users' processes).
port_owner() {
    command -v ss >/dev/null 2>&1 || return 0
    ss -Hltnp "sport = :$1" 2>/dev/null | grep -o 'users:(("[^"]*"' | head -1 | sed 's/users:(("//; s/"$//' || true
}

port_in_use() {
    local p="$1"
    # Ports published by any container (Docker may not show up in ss on every setup).
    docker ps --format '{{.Ports}}' 2>/dev/null | tr ',' '\n' | grep -Eq "[:]$p->" && return 0
    if command -v ss >/dev/null 2>&1; then
        ss -Hltn "sport = :$p" 2>/dev/null | grep -q .
    elif command -v lsof >/dev/null 2>&1; then
        lsof -nP -iTCP:"$p" -sTCP:LISTEN >/dev/null 2>&1
    elif command -v netstat >/dev/null 2>&1; then
        netstat -ltn 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]$p\$"
    else
        die "Can't check whether port $p is free: none of ss, lsof or netstat is installed."
    fi
}

project_running() { [ -n "$(docker ps -q --filter "label=com.docker.compose.project=$PROJECT" 2>/dev/null)" ]; }
project_exists()  { [ -n "$(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT" 2>/dev/null)" ] \
                    || [ -n "$(docker volume ls -q --filter "label=com.docker.compose.project=$PROJECT" 2>/dev/null)" ]; }

check_docker() {
    command -v docker >/dev/null 2>&1 || die "Docker isn't installed. Run: sudo $0 install-docker"
    docker info >/dev/null 2>&1 || die "Can't reach Docker. Run with sudo (or as a user in the docker group)."
    docker compose version >/dev/null 2>&1 || die "The Docker Compose plugin is missing. Run: sudo $0 install-docker"
}

# --- Docker setup -------------------------------------------------------------------------------

# ok | missing | nocompose | stopped | noaccess | podman
docker_state() {
    if ! command -v docker >/dev/null 2>&1; then echo missing
    elif docker --version 2>/dev/null | grep -qi podman; then echo podman
    elif ! docker compose version >/dev/null 2>&1; then echo nocompose
    elif docker info >/dev/null 2>&1; then echo ok
    elif [ "$(id -u)" != 0 ]; then echo noaccess
    else echo stopped; fi
}

docker_plan() {
    case "$1" in
        missing)   echo "install Docker Engine and Compose from download.docker.com, then start it" ;;
        nocompose) echo "install the Docker Compose plugin from download.docker.com" ;;
        stopped)   echo "start the Docker service (and enable it at boot)" ;;
        ok)        echo "use the Docker already installed (left as it is)" ;;
    esac
}

# Prints "apt <ubuntu|debian> <codename>" or "dnf <fedora|rhel|centos>", or fails.
docker_repo_for_os() {
    [ -r /etc/os-release ] || return 1
    (
        # shellcheck disable=SC1091
        . /etc/os-release
        like=" ${ID:-} ${ID_LIKE:-} "
        case "$like" in
            *" ubuntu "*) echo "apt ubuntu ${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}" ;;
            *" debian "*) echo "apt debian ${VERSION_CODENAME:-}" ;;
            *" fedora "*) if [ "${ID:-}" = fedora ]; then echo "dnf fedora"; else echo "dnf centos"; fi ;;
            *" rhel "*|*" centos "*) if [ "${ID:-}" = rhel ]; then echo "dnf rhel"; else echo "dnf centos"; fi ;;
            *) exit 1 ;;
        esac
    )
}

add_docker_repo() {
    local repo; repo="$(docker_repo_for_os)" || die "Can't install Docker automatically on this Linux distribution.
Install Docker Engine and the Compose plugin (https://docs.docker.com/engine/install/), then run this again."
    local tool os codename
    read -r tool os codename <<< "$repo"
    set -- "$tool" "$os" "${codename:-}"
    say "Adding Docker's package repository ($2)..."
    if [ "$1" = apt ]; then
        [ -n "${3:-}" ] || die "Can't tell this Debian/Ubuntu release's codename from /etc/os-release."
        export DEBIAN_FRONTEND=noninteractive
        if ! dpkg -s ca-certificates curl >/dev/null 2>&1; then
            apt-get -o DPkg::Lock::Timeout=300 update -qq || die "apt-get update failed because of one of this machine's
package sources (above), which this installer won't change. Fix that source, or install curl and
ca-certificates yourself, then run this again."
            apt-get -o DPkg::Lock::Timeout=300 install -y -qq ca-certificates curl
        fi
        install -m 0755 -d "$(dirname "$APT_KEY")"
        curl -fsSL "https://download.docker.com/linux/$2/gpg" -o "$APT_KEY"
        chmod a+r "$APT_KEY"
        echo "deb [arch=$(dpkg --print-architecture) signed-by=$APT_KEY] https://download.docker.com/linux/$2 $3 stable" > "$APT_LIST"
        # Refresh only Docker's list: other sources on this machine can't stop us, and we don't touch them.
        apt_update_docker_only
    else
        command -v curl >/dev/null 2>&1 || dnf -y -q install curl
        curl -fsSL "https://download.docker.com/linux/$2/docker-ce.repo" -o "$DNF_REPO"
    fi
}

apt_update_docker_only() {
    apt-get -o DPkg::Lock::Timeout=300 update -qq \
        -o Dir::Etc::sourcelist="$APT_LIST" -o Dir::Etc::sourceparts="-" -o APT::Get::List-Cleanup="0"
}

pkg_install() {
    if command -v apt-get >/dev/null 2>&1; then
        DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y -qq "$@"
    else
        dnf -y -q install "$@"
    fi
}

start_docker() {
    say "Starting Docker..."
    if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
        systemctl enable --now docker.service
    elif command -v service >/dev/null 2>&1; then
        service docker start
    else
        die "Can't start Docker: no systemd or service command. Start dockerd, then run this again."
    fi
    for _ in $(seq 1 30); do docker info >/dev/null 2>&1 && return 0; sleep 1; done
    die "Docker didn't start. See: journalctl -u docker"
}

# Makes Docker usable. Records in DOCKER_ADDED what it installed, for uninstall --remove-docker.
setup_docker() {
    local state; state="$(docker_state)"
    case "$state" in
        ok) return 0 ;;
        podman) die "\"docker\" here is Podman. Install Docker Engine yourself, or use a machine without Podman." ;;
        noaccess) die "Can't reach Docker. Run with sudo (or as a user in the docker group)." ;;
    esac
    [ "$(id -u)" = 0 ] || die "Setting up Docker needs root. Run with sudo."
    case "$state" in
        missing)
            command -v dockerd >/dev/null 2>&1 && die "dockerd is installed without the docker command; fix that install first."
            add_docker_repo
            say "Installing Docker Engine..."
            # shellcheck disable=SC2086
            pkg_install $DOCKER_PACKAGES
            DOCKER_ADDED=engine
            start_docker ;;
        nocompose)
            add_docker_repo
            say "Installing the Docker Compose plugin..."
            pkg_install docker-compose-plugin
            DOCKER_ADDED=compose
            docker info >/dev/null 2>&1 || start_docker ;;
        stopped)
            start_docker ;;
    esac
    docker compose version >/dev/null 2>&1 || die "Docker Compose still isn't working after setup."
    say "Docker is ready: $(docker --version)"
}

remove_docker() {
    local added="$1"
    case "$added" in
        engine)
            if [ -n "$(docker ps -aq 2>/dev/null)" ] || [ -n "$(docker volume ls -q 2>/dev/null)" ] \
               || [ -n "$(docker images -aq 2>/dev/null)" ]; then
                warn "Docker now holds other containers, volumes or images, so it was kept."; return 0
            fi
            say "Removing Docker Engine, which this installer installed..."
            if [ -d /run/systemd/system ]; then systemctl disable --now docker.service docker.socket containerd.service >/dev/null 2>&1 || true
            else service docker stop >/dev/null 2>&1 || true; fi
            if command -v apt-get >/dev/null 2>&1; then
                # shellcheck disable=SC2086
                DEBIAN_FRONTEND=noninteractive apt-get purge -y -q $DOCKER_PACKAGES docker-ce-rootless-extras || true
                DEBIAN_FRONTEND=noninteractive apt-get autoremove -y -q || true
            else
                # shellcheck disable=SC2086
                dnf -y -q remove $DOCKER_PACKAGES docker-ce-rootless-extras || true
            fi
            rm -rf /var/lib/docker /var/lib/containerd /opt/containerd 2>/dev/null \
                || warn "Couldn't delete all of /var/lib/docker; remove what's left by hand." ;;
        compose)
            say "Removing the Docker Compose plugin, which this installer installed..."
            if command -v apt-get >/dev/null 2>&1; then DEBIAN_FRONTEND=noninteractive apt-get purge -y -q docker-compose-plugin || true
            else dnf -y -q remove docker-compose-plugin || true; fi ;;
        *) return 0 ;;
    esac
    rm -f "$APT_LIST" "$APT_KEY" "$DNF_REPO"
    # Drop Docker's cached package list now that its source is gone (other lists are left alone).
    rm -f /var/lib/apt/lists/download.docker.com_* 2>/dev/null || true
}

load_env() {
    [ -f "$DIR/review.env" ] || return 0
    local k v
    while IFS='=' read -r k v; do
        case "$k" in
            MODE) MODE="${MODE:-$v}" ;;
            REVIEW_DOMAIN) DOMAIN="${DOMAIN:-$v}" ;;
            HTTP_PORT) HTTP_PORT="${HTTP_PORT:-$v}" ;;
            PUBLIC_HOST) PUBLIC_HOST="${PUBLIC_HOST:-$v}" ;;
            REVIEW_USER) USER_NAME="${USER_NAME:-$v}" ;;
            REVIEW_PASSWORD) PASSWORD="${PASSWORD:-$v}" ;;
            FETCH_BLENDER) FETCH_BLENDER="${FETCH_BLENDER:-$v}" ;;
        esac
    done < "$DIR/review.env"
}

require_installed() {
    [ -f "$DIR/$MARKER" ] || die "No App Review server is installed in $DIR (use --dir if it's elsewhere)."
    load_env
    [ -n "$MODE" ] || die "$DIR/review.env is missing MODE."
}

address() {
    if [ "$MODE" = https ] || [ "$MODE" = proxy ]; then printf 'https://%s' "$DOMAIN"
    else printf 'http://%s:%s' "$(public_host)" "$HTTP_PORT"; fi
}

public_host() {
    local ip
    [ -n "$PUBLIC_HOST" ] && { printf '%s' "$PUBLIC_HOST"; return; }
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')" || true
    printf '%s' "${ip:-<this-server>}"
}

extract_app() {
    local dest="$1" here line
    rm -rf "$dest.new" && mkdir -p "$dest.new"
    line="$(awk '/^__PAYLOAD_BELOW__$/ { print NR + 1; exit }' "$0")"
    if [ -n "$line" ]; then
        tail -n +"$line" "$0" | base64 -d | tar -xzf - -C "$dest.new"
    else
        # Running from a checkout: testserver/review/install.sh
        here="$(cd "$(dirname "$0")/.." && pwd)"
        [ -f "$here/Dockerfile" ] || die "No payload in this script and no test server next to it."
        tar -C "$here" --exclude='__pycache__' --exclude='*.pyc' --exclude='media-out' --exclude='review/dist' \
            -czf - Dockerfile .dockerignore server media/generate.sh tests review | tar -xzf - -C "$dest.new"
    fi
    rm -rf "$dest" && mv "$dest.new" "$dest"
}

wait_healthy() {
    local id status
    say "Waiting for the server (the first start generates the test media, which takes a few minutes)..."
    for _ in $(seq 1 180); do
        id="$(compose ps -q xtream-mock 2>/dev/null || true)"
        if [ -n "$id" ]; then
            status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$id" 2>/dev/null || true)"
            [ "$status" = healthy ] && return 0
        fi
        id="$(compose ps -a -q media-init 2>/dev/null || true)"
        if [ -n "$id" ] && [ "$(docker inspect -f '{{.State.Status}}' "$id")" = exited ] && \
           [ "$(docker inspect -f '{{.State.ExitCode}}' "$id")" != 0 ]; then
            compose logs --tail 30 media-init >&2 || true
            die "Generating the test media failed (log above)."
        fi
        sleep 5
    done
    die "The server didn't become healthy in 15 minutes. See: $0 logs --dir $DIR"
}

cmd_install() {
    [ "$(uname -s)" = Linux ] || warn "This is meant for a Linux server; carrying on anyway."
    local dstate; dstate="$(docker_state)"
    case "$dstate" in
        podman) die "\"docker\" here is Podman. Install Docker Engine yourself, or use a machine without Podman." ;;
        noaccess) die "Can't reach Docker. Run with sudo (or as a user in the docker group)." ;;
        ok) ;;
        *) [ "$(id -u)" = 0 ] || die "Docker needs setting up ($(docker_plan "$dstate")), which needs root. Run with sudo." ;;
    esac

    local fresh=1 old_mode=""
    if [ -e "$DIR" ] && [ ! -f "$DIR/$MARKER" ]; then
        [ -z "$(ls -A "$DIR" 2>/dev/null)" ] || die "$DIR exists and wasn't made by this installer. Choose another --dir."
    fi
    if [ -f "$DIR/$MARKER" ]; then
        fresh=0
        local new_mode="$MODE" new_domain="$DOMAIN" new_port="$HTTP_PORT"
        load_env
        old_mode="$MODE"
        if [ -n "$new_mode" ]; then MODE="$new_mode" HTTP_PORT="$new_port" DOMAIN="${new_domain:-$DOMAIN}"; fi
    elif project_exists; then
        die "Docker already has a \"$PROJECT\" project that this folder didn't make. Is it installed with another --dir?"
    fi

    MODE="${MODE:-https}"
    if [ "$MODE" != http ]; then DOMAIN="${DOMAIN:-$DEFAULT_DOMAIN}"; fi
    if [ "$MODE" != http ]; then
        [[ "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ && "$DOMAIN" == *.* ]] || die "\"$DOMAIN\" isn't a valid domain name."
    fi
    if [ "$MODE" != https ]; then
        [[ "$HTTP_PORT" =~ ^[0-9]+$ ]] && [ "$HTTP_PORT" -ge 1 ] && [ "$HTTP_PORT" -le 65535 ] || die "\"$HTTP_PORT\" isn't a valid port."
    fi

    USER_NAME="${USER_NAME:-review}"
    [[ "$USER_NAME" =~ ^[A-Za-z0-9_.-]+$ ]] || die "The username may use only letters, digits, '.', '_' and '-'."
    if [ -z "$PASSWORD" ]; then
        # Read a fixed amount: "tr < /dev/urandom | head" ends with SIGPIPE, which pipefail turns into an exit.
        PASSWORD="$(head -c 1024 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | cut -c1-20)"
    fi
    [[ "$PASSWORD" =~ ^[A-Za-z0-9_.-]{8,}$ ]] || die "The password needs 8 or more letters, digits, '.', '_' or '-'."
    FETCH_BLENDER="${FETCH_BLENDER:-1}"

    # Ports: only ever bind ports nothing else is using.
    local ports
    case "$MODE" in https) ports="80 443" ;; proxy) ports="127.0.0.1:$HTTP_PORT" ;; *) ports="$HTTP_PORT" ;; esac
    if [ "$fresh" = 1 ] || [ "$MODE" != "$old_mode" ] || ! project_running; then
        for p in $ports; do
            p="${p#127.0.0.1:}"
            if port_in_use "$p"; then
                if [ "$MODE" = https ]; then
                    local who; who="$(port_owner "$p")"
                    die "Port $p is already in use${who:+ by $who}, which this installer won't touch.
If that web server is the one you use (with certbot) for this machine's sites, run:
  $0 install --proxy-port 8090
and it will listen on 127.0.0.1:8090 and write a site config for $DOMAIN for that web server.
Or use --http-port PORT to serve plain HTTP on a free port."
                else
                    die "Port $p is already in use. Choose another port."
                fi
            fi
        done
    fi

    if [ "$MODE" != http ]; then
        local resolved; resolved="$(getent hosts "$DOMAIN" 2>/dev/null | awk '{print $1}' | head -1 || true)"
        [ -n "$resolved" ] || warn "$DOMAIN doesn't resolve yet. Let's Encrypt needs a DNS record pointing at this server."
    fi

    say "This will install the TSE-S IPTV App Review server:"
    say "  Folder:   $DIR"
    say "  Address:  $(address)"
    say "  Login:    $USER_NAME"
    say "  Project:  Docker project \"$PROJECT\" (its own containers, network, volumes and image)"
    say "  Ports:    $ports"
    say "  Docker:   $(docker_plan "$dstate")"
    confirm "Continue?"

    mkdir -p "$DIR" || die "Can't create $DIR. Run with sudo, or pass --dir somewhere you can write."
    touch "$DIR/$MARKER"
    setup_docker
    [ -z "$DOCKER_ADDED" ] || [ -s "$DIR/$DOCKER_MARK" ] || echo "$DOCKER_ADDED" > "$DIR/$DOCKER_MARK"
    extract_app "$DIR/app"
    ( umask 077
      { echo "MODE=$MODE"; echo "REVIEW_DOMAIN=$DOMAIN"; echo "HTTP_PORT=$HTTP_PORT"; echo "PUBLIC_HOST=$PUBLIC_HOST"
        echo "REVIEW_USER=$USER_NAME"; echo "REVIEW_PASSWORD=$PASSWORD"
        echo "FETCH_BLENDER=$FETCH_BLENDER"; } > "$DIR/review.env" )

    # A mode change: stop the old set first so its ports and Caddy container go away.
    if [ "$fresh" = 0 ]; then
        docker compose -p "$PROJECT" down --remove-orphans >/dev/null 2>&1 || true
    fi
    compose up -d --build --remove-orphans
    wait_healthy

    local check
    check="$(address)/player_api.php?username=$USER_NAME&password=$PASSWORD"
    if [ "$MODE" = proxy ]; then
        write_proxy_configs
        if command -v curl >/dev/null 2>&1 && curl -fsS --max-time 10 -o /dev/null "http://127.0.0.1:$HTTP_PORT/health"; then
            say "Local check passed."
        fi
        if command -v curl >/dev/null 2>&1 && curl -fsS --max-time 10 -o /dev/null "$check" 2>/dev/null; then
            say "$(address) already reaches the server."
        else
            print_proxy_steps
        fi
    elif [ "$MODE" = https ]; then
        say "Checking $(address) (getting the certificate can take a minute)..."
        local ok=0
        command -v curl >/dev/null 2>&1 || { warn "curl isn't installed, so the HTTPS check was skipped."; print_review_info; return; }
        for _ in $(seq 1 12); do
            if curl -fsS --max-time 10 -o /dev/null "$check" 2>/dev/null; then ok=1; break; fi
            sleep 10
        done
        if [ "$ok" = 1 ]; then say "HTTPS check passed."
        else warn "Couldn't reach $(address) yet. Check DNS and that ports 80 and 443 are open in the firewall."; fi
    else
        if ! command -v curl >/dev/null 2>&1; then
            warn "curl isn't installed, so the local check was skipped."
        elif curl -fsS --max-time 10 -o /dev/null "http://127.0.0.1:$HTTP_PORT/player_api.php?username=$USER_NAME&password=$PASSWORD"; then
            say "Local check passed."
        else
            warn "The local check failed. See: $0 logs --dir $DIR"
        fi
        say "Open port $HTTP_PORT in the firewall if it isn't already."
    fi
    print_review_info
}

write_proxy_configs() {
    cat > "$DIR/nginx-site.conf" <<EOF
# nginx site for the TSE-S IPTV App Review server. Made by the installer; nginx doesn't use it until
# you link it in (see "$0 status"). Then run: certbot --nginx -d $DOMAIN
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;

    location / {
        proxy_pass http://127.0.0.1:$HTTP_PORT;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header Range \$http_range;
        proxy_buffering off;
        proxy_request_buffering off;
        proxy_read_timeout 1h;
        proxy_send_timeout 1h;
    }
}
EOF
    cat > "$DIR/apache-site.conf" <<EOF
# Apache site for the TSE-S IPTV App Review server. Made by the installer; Apache doesn't use it until
# you enable it (see "$0 status"). Needs: a2enmod proxy proxy_http headers
# Then run: certbot --apache -d $DOMAIN
<VirtualHost *:80>
    ServerName $DOMAIN
    ProxyPreserveHost On
    ProxyTimeout 3600
    ProxyPass        / http://127.0.0.1:$HTTP_PORT/ flushpackets=on
    ProxyPassReverse / http://127.0.0.1:$HTTP_PORT/
    RequestHeader set X-Forwarded-Proto expr=%{REQUEST_SCHEME}
</VirtualHost>
EOF
}

print_proxy_steps() {
    local web=""
    command -v nginx >/dev/null 2>&1 && web=nginx
    [ -z "$web" ] && { command -v apache2 >/dev/null 2>&1 || command -v httpd >/dev/null 2>&1; } && web=apache
    say ""
    say "One step left: point your web server at the review server. This installer doesn't edit web server"
    say "config, so run these yourself:"
    if [ "$web" != apache ]; then
        cat <<EOF

  nginx:
    sudo cp $DIR/nginx-site.conf /etc/nginx/sites-available/$DOMAIN
    sudo ln -s /etc/nginx/sites-available/$DOMAIN /etc/nginx/sites-enabled/   # or copy to /etc/nginx/conf.d/$DOMAIN.conf
    sudo nginx -t && sudo systemctl reload nginx
    sudo certbot --nginx -d $DOMAIN
EOF
    fi
    if [ "$web" != nginx ]; then
        cat <<EOF

  Apache:
    sudo a2enmod proxy proxy_http headers
    sudo cp $DIR/apache-site.conf /etc/apache2/sites-available/$DOMAIN.conf && sudo a2ensite $DOMAIN
    sudo apachectl configtest && sudo systemctl reload apache2
    sudo certbot --apache -d $DOMAIN
EOF
    fi
    say ""
    say "Then check: curl -s https://$DOMAIN/health"
}

print_review_info() {
    cat <<EOF

The App Review server is running.

For App Store Connect > App Review Information: turn on "Sign-in required" and enter
  Username: $USER_NAME
  Password: $PASSWORD
and add to the notes:

  TSE-S IPTV is a player and ships with no content. To review it, choose "Server and login"
  on first launch and enter Server: $(address), Username: $USER_NAME and the password above.
  This test server, run by the developer, carries only generated test patterns and Big Buck
  Bunny (CC BY 3.0, Blender Foundation).

The login is kept in $DIR/review.env. Remove everything with: $0 uninstall --dir $DIR
EOF
}

cmd_status() {
    check_docker; require_installed
    compose ps
    say ""
    say "Address:  $(address)"
    say "Username: $USER_NAME"
    say "Password: $PASSWORD"
    if [ "$MODE" = proxy ]; then
        say "Local:    http://127.0.0.1:$HTTP_PORT (your web server proxies $DOMAIN here)"
        print_proxy_steps
    fi
}

cmd_logs() { check_docker; require_installed; compose logs -f --tail 100; }

cmd_uninstall() {
    local added=""; [ -f "$DIR/$DOCKER_MARK" ] && added="$(cat "$DIR/$DOCKER_MARK")"
    if [ ! -f "$DIR/$MARKER" ] && [ -n "$added" ] && [ "$REMOVE_DOCKER" = 1 ]; then
        # The server is already gone; only Docker, which this installer set up, is left.
        [ "$(id -u)" = 0 ] || die "--remove-docker needs root. Run with sudo."
        confirm "Remove Docker ($added), which this installer installed?"
        remove_docker "$added"
        rm -f "${DIR:?}/$DOCKER_MARK"; rmdir "$DIR" 2>/dev/null || true
        say "Done."; return 0
    fi
    check_docker; require_installed
    say "This removes the App Review server: the \"$PROJECT\" containers, network, volumes and image, and $DIR."
    if [ "$REMOVE_DOCKER" = 1 ]; then
        case "$added" in
            engine) say "It also removes Docker Engine, which this installer installed, unless something else now uses it." ;;
            compose) say "It also removes the Docker Compose plugin, which this installer installed." ;;
            *) say "Docker wasn't installed by this installer, so --remove-docker leaves it alone." ;;
        esac
        [ -z "$added" ] || [ "$(id -u)" = 0 ] || die "--remove-docker needs root. Run with sudo."
    fi
    confirm "Uninstall?"
    compose down --volumes --remove-orphans --rmi local || true
    # Volumes left by an earlier mode (for example Caddy's, after switching to --http-port).
    # Compose labels everything it makes with the project name, so this matches only ours.
    docker volume ls -q --filter "label=com.docker.compose.project=$PROJECT" | xargs -r docker volume rm >/dev/null || true
    docker network ls -q --filter "label=com.docker.compose.project=$PROJECT" | xargs -r docker network rm >/dev/null || true
    docker image rm tse-s/testserver:review >/dev/null 2>&1 || true
    if [ "$REMOVE_DOCKER" = 1 ] && [ "$added" = engine ]; then
        # The base images were pulled for us; anything else would make remove_docker keep Docker.
        docker image rm caddy:2.8-alpine python:3.12-slim >/dev/null 2>&1 || true
        docker builder prune -af >/dev/null 2>&1 || true
    fi
    if [ "$REMOVE_DOCKER" = 1 ] && [ -n "$added" ]; then remove_docker "$added"; fi
    rm -rf "${DIR:?}/app" "${DIR:?}/review.env" "${DIR:?}/$MARKER" "${DIR:?}/nginx-site.conf" "${DIR:?}/apache-site.conf"
    if [ "$REMOVE_DOCKER" = 1 ] || [ -z "$added" ]; then rm -f "${DIR:?}/$DOCKER_MARK"; fi
    if [ "$MODE" = proxy ]; then
        say "Remove the $DOMAIN site from your web server too (and, if you like, its certificate: certbot delete --cert-name $DOMAIN)."
    fi
    rmdir "$DIR" 2>/dev/null || [ -f "$DIR/$DOCKER_MARK" ] || warn "$DIR still holds files this installer didn't make, so it was kept."
    if [ -f "$DIR/$DOCKER_MARK" ]; then
        say "Uninstalled. Docker, which this installer set up, was kept; remove it with: $0 uninstall --remove-docker --dir $DIR"
    else
        say "Uninstalled."
    fi
}

cmd_install_docker() {
    local state; state="$(docker_state)"
    [ "$state" = ok ] && { say "Docker is already working: $(docker --version). Nothing to do."; return 0; }
    say "Docker: $(docker_plan "$state")"
    confirm "Continue?"
    setup_docker
    if [ -n "$DOCKER_ADDED" ]; then
        mkdir -p "$DIR" && { [ -s "$DIR/$DOCKER_MARK" ] || echo "$DOCKER_ADDED" > "$DIR/$DOCKER_MARK"; }
    fi
}

main() {
    local cmd="${1:-}"; [ $# -gt 0 ] && shift
    while [ $# -gt 0 ]; do
        case "$1" in
            --domain) DOMAIN="${2:-}"; shift 2 ;;
            --http-port) MODE=http HTTP_PORT="${2:-}"; shift 2 ;;
            --proxy-port) PROXY=1 HTTP_PORT="${2:-}"; shift 2 ;;
            --host) PUBLIC_HOST="${2:-}"; shift 2 ;;
            --user) USER_NAME="${2:-}"; shift 2 ;;
            --password) PASSWORD="${2:-}"; shift 2 ;;
            --dir) DIR="${2:-}"; shift 2 ;;
            --no-film) FETCH_BLENDER=0; shift ;;
            --remove-docker) REMOVE_DOCKER=1; shift ;;
            --yes|-y) ASSUME_YES=1; shift ;;
            -h|--help) usage 0 ;;
            *) say "Unknown option: $1"; usage 1 ;;
        esac
    done
    if [ "$PROXY" = 1 ]; then
        [ "$MODE" != http ] || die "Use --proxy-port or --http-port, not both."
        MODE=proxy
    elif [ -z "$MODE" ] && [ -n "$DOMAIN" ]; then
        MODE=https
    fi
    [ -n "$DIR" ] && [ "$DIR" != / ] || die "--dir can't be empty or /."
    case "$DIR" in /*) ;; *) DIR="$(pwd)/$DIR" ;; esac
    case "$cmd" in
        install) cmd_install ;;
        status) cmd_status ;;
        logs) cmd_logs ;;
        uninstall) cmd_uninstall ;;
        install-docker) cmd_install_docker ;;
        ""|-h|--help|help) usage 0 ;;
        *) say "Unknown command: $cmd"; usage 1 ;;
    esac
}

main "$@"
exit 0
