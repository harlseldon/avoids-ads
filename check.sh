#!/usr/bin/env bash
# Comprueba de punta a punta que Pi-hole está filtrando la casa.
# Uso: ./check.sh        (tarda ~1 min: escanea la LAN y prueba el DHCP del ONT)
#
# Cada línea es ✓ / ✗ / ⚠. Un ✗ significa que algo dejó de filtrar.

cd "$(dirname "$0")"
P=192.168.100.7
DB=/etc/pihole/pihole-FTL.db
ok()   { printf '  \e[32m✓\e[0m %s\n' "$*"; }
bad()  { printf '  \e[31m✗\e[0m %s\n' "$*"; }
warn() { printf '  \e[33m⚠\e[0m %s\n' "$*"; }
q()    { docker run --rm --net=host alpine nslookup -type=a "$1" "$2" 2>/dev/null | awk '/^Address: /{a=$2} END{print a}'; }
sql()  { docker exec pihole pihole-FTL sqlite3 "$DB" "$1" 2>/dev/null; }

echo "Servicio"
for c in pihole avoids-doh avoids-dhcp; do
  s=$(docker inspect -f '{{.State.Status}}' "$c" 2>/dev/null)
  [ "$s" = running ] && ok "$c en marcha" || bad "$c: ${s:-no existe}"
done
ip -4 -o addr show enp3s0 | grep -q "$P/24" && ! ip -4 -o addr show enp3s0 | grep -q dynamic \
  && ok "este equipo tiene $P fija" || bad "este equipo NO tiene $P fija — Pi-hole inalcanzable desde la LAN"

echo "Resolución"
[ -n "$(q github.com $P)" ] && [ "$(q github.com $P)" != 0.0.0.0 ] && ok "resuelve dominios normales" || bad "no resuelve github.com"
[ "$(q doubleclick.net $P)" = 0.0.0.0 ]            && ok "bloquea anuncios"             || bad "doubleclick.net NO bloqueado"
[ "$(q mozilla.cloudflare-dns.com $P)" = 0.0.0.0 ] && ok "bloquea DoH de navegadores"   || bad "DoH de Firefox NO bloqueado"
[ -n "$(q github.com 100.90.4.57)" ]                && ok "responde por Tailscale"       || bad "no responde por Tailscale"
docker exec pihole dig +dnssec +timeout=6 @127.0.0.1 cloudflare.com A 2>/dev/null | grep -q 'flags:.* ad' \
  && ok "DNSSEC validando (DoT esquiva el secuestro del ISP)" || bad "DNSSEC sin flag ad — revisar avoids-doh"

echo "Tailscale"
# Toda la tailnet usa 100.90.4.57 como único DNS: si este equipo se cae de la
# tailnet, los dispositivos con Tailscale encendido se quedan sin internet.
ts=$(tailscale status --json 2>/dev/null)
st=$(jq -r '.BackendState // empty' <<<"$ts" 2>/dev/null)
[ "$st" = Running ] && ok "este equipo está en la tailnet" \
  || bad "Tailscale en estado '${st:-sin respuesta}' — la tailnet se queda sin DNS (sudo tailscale up)"
ip -4 -o addr show tailscale0 2>/dev/null | grep -q '100\.90\.4\.57/' \
  && ok "tailscale0 tiene 100.90.4.57" || bad "tailscale0 sin 100.90.4.57 — Pi-hole inalcanzable por Tailscale"
exp=$(jq -r '.Self.KeyExpiry // empty' <<<"$ts" 2>/dev/null)
if [ -z "$exp" ]; then ok "la clave no caduca"
else
  d=$(( ($(date -d "$exp" +%s) - $(date +%s)) / 86400 ))
  msg="la clave caduca el ${exp%%T*} (en $d días) — desactívala: admin › Machines › omarchy › Disable key expiry"
  [ "$d" -lt 14 ] && bad "$msg" || warn "$msg"
fi
[ "$(cat /proc/sys/net/ipv4/ip_nonlocal_bind)" = 1 ] && ok "Pi-hole puede arrancar aunque Tailscale esté caído" \
  || warn "ip_nonlocal_bind=0 — si Tailscale no está arriba, Pi-hole no arranca (instalar 90-nonlocal-bind.conf)"
v=$(tailscale version 2>/dev/null | head -1); dv=$(jq -r '.Version // empty' <<<"$ts" | cut -d- -f1)
[ -z "$dv" ] || [ "$v" = "$dv" ] || warn "tailscaled corre $dv pero está instalado $v (sudo systemctl restart tailscaled)"
n=$(sql "select count(*) from queries where client like '100.%' and client!='100.90.4.57' and timestamp > strftime('%s','now','-1 hour');")
# Si tailscaled reordena el firewall por delante de Docker, su regla
# ts-postrouting enmascara las consultas de la tailnet: llegan como el gateway
# del bridge (172.30.0.1) y el panel pierde qué equipo es cada uno.
m=$(sql "select count(*) from queries where client='172.30.0.1' and timestamp > strftime('%s','now','-1 hour');")
[ "${n:-0}" -gt 0 ] && ok "dispositivos de la tailnet consultando ($n en la última hora)"
[ "${m:-0}" -gt 0 ] && warn "$m consultas de la tailnet llegan enmascaradas como 172.30.0.1 (sin nombre de equipo) — sudo tailscale set --snat-subnet-routes=false"
[ "${n:-0}" -gt 0 ] || [ "${m:-0}" -gt 0 ] || warn "ningún dispositivo de la tailnet ha consultado en la última hora"

echo "Reparto en la casa"
off=$(docker run --rm --net=host --cap-add=NET_ADMIN --cap-add=NET_RAW alpine sh -c \
  'apk add -q nmap nmap-scripts >/dev/null 2>&1; timeout 40 nmap --script broadcast-dhcp-discover -e enp3s0 2>&1' \
  | grep -c 'Server Identifier: 192.168.100.1')
[ "$off" = 0 ] && ok "el DHCP del ONT sigue apagado" || bad "el ONT volvió a repartir DHCP — la casa dejó de usar Pi-hole"
# Lo que importa es si el ONT se ANUNCIA por IPv6 (Router Advertisement con su
# DNS), no si responde: aunque deje de anunciarse, sigue contestando DNS en
# fe80::1 a quien le pregunte directamente. rdisc6 sale con 0 si recibe un RA.
if docker run --rm --net=host --cap-add=NET_ADMIN --cap-add=NET_RAW alpine sh -c \
    'apk add -q ndisc6 >/dev/null 2>&1; rdisc6 -1 -w 3000 -r 3 enp3s0' >/dev/null 2>&1; then
  warn "el ONT anuncia IPv6: los equipos reciben fe80::1 como DNS y se saltan Pi-hole (LAN → DHCPv6 Server)"
else
  ok "el ONT no anuncia IPv6 (sin fuga de DNS por fe80::1)"
fi

echo "Equipos de la LAN (últimas 24 h)"
for ip in $(docker run --rm --net=host --cap-add=NET_RAW --cap-add=NET_ADMIN alpine sh -c \
    'apk add -q nmap >/dev/null 2>&1; nmap -sn -PR 192.168.100.0/24 2>&1' | grep -oE '192\.168\.100\.[0-9]+' | sort -t. -k4 -n -u); do
  [ "$ip" = 192.168.100.1 ] || [ "$ip" = "$P" ] && continue
  r=$(sql "select count(*)||' consultas, '||coalesce(sum(status in (1,4,5,9,10,11)),0)||' bloqueadas' from queries where client='$ip' and timestamp > strftime('%s','now','-24 hours');")
  n=$(docker exec pihole dig -x "$ip" @127.0.0.1 +short 2>/dev/null | sed 's/\.$//')
  case "$r" in 0\ *) warn "$ip ${n:+($n) }no ha consultado a Pi-hole — concesión vieja del ONT o DNS propio" ;;
               *)    ok   "$ip ${n:+($n) }$r" ;; esac
done
