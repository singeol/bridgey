#!/bin/sh
set -eu
cd "$(dirname "$0")"
umask 077
domain=${1:-}
if [ -z "$domain" ]; then
    printf 'DNS name pointing at this server (e.g. relay.example.org): '
    read -r domain
fi
if ! printf '%s\n' "$domain" | LC_ALL=C grep -Eq '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$' ||
   [ "${#domain}" -gt 253 ] || [ "$(printf '%s' "$domain" | wc -l)" -ne 0 ]; then
    echo 'Enter a lowercase DNS name without a protocol, port or path.' >&2
    exit 1
fi
case "$domain" in *.local|*.localhost) echo 'Use a public DNS name.' >&2; exit 1 ;; esac
docker compose version >/dev/null
if [ -n "${RELAY_DOMAIN:-}" ] && [ "$RELAY_DOMAIN" != "$domain" ]; then
    echo 'RELAY_DOMAIN in the environment conflicts with your domain.' >&2
    exit 1
fi
if [ -e .env ] && [ "$(cat .env)" != "RELAY_DOMAIN=$domain" ]; then
    echo 'Existing .env differs. Review it before changing the relay domain.' >&2
    exit 1
fi
printf "Use TCP 443 on this host and accept Let's Encrypt terms (https://letsencrypt.org/repository/)? [y/N] "
read -r answer
case "$answer" in y|Y|yes|YES) ;; *) exit 1 ;; esac
if [ ! -e .env ]; then printf 'RELAY_DOMAIN=%s\n' "$domain" > .env; fi
export RELAY_DOMAIN="$domain"
docker compose up --build -d
printf 'Private setup code for Bridgey on your Mac. Do not share it.\n'
docker compose exec -T relay /bridgey-relay code
