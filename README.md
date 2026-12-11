# avoids-ads — Pi-hole para toda la casa

Bloqueo de anuncios y rastreadores a nivel DNS para la LAN y para el tailnet.

```
                    [dnsmasq] ──DHCP──▶ "tu DNS es 192.168.100.7"
                        │                        │
cliente LAN ──udp/53──▶ 192.168.100.7 ──▶ [pihole] ──▶ [coredns] ──TLS/853──▶ Cloudflare
                                             │
                                        82 562 dominios
                                          bloqueados
```

| | |
|---|---|
| Panel | http://192.168.100.7:8081 (LAN) · http://100.90.4.57:8081 (Tailscale) · http://127.0.0.1:8081 |
| Contraseña | en `.env` (`PIHOLE_PASSWORD`), generada aleatoria, fuera de git |
| DNS a repartir | `192.168.100.7` |
| Arriba/abajo | `docker compose up -d` / `docker compose down` |
| **¿Está filtrando?** | `./check.sh` — ✓/✗/⚠ de punta a punta, ~1 min |

## El hallazgo que define este diseño

**El ISP secuestra todo el UDP/53 saliente.** Comprobado así:

```
$ dig +short @192.0.2.1 github.com A
140.82.114.4
```

`192.0.2.1` es una dirección de documentación (RFC 5737): no existe en internet y
no puede responder nada. Que conteste significa que el router o el ISP intercepta
las consultas y las responde con su propio resolver.

Ese resolver **borra los RRSIG**, así que con `dnssec = true` y upstream
`1.1.1.1` la validación quedaba en `ABANDONED` y **todo** devolvía SERVFAIL.
Lo confirma la ausencia del flag `ad` y una respuesta DS de 80 bytes sin firma,
mientras que la misma consulta por DoH sí venía firmada.

Consecuencias, más allá de DNSSEC: mientras el DNS vaya en claro por el 53,
poner `1.1.1.1` como upstream **no sirve de nada** — el ISP ve y puede alterar
cada consulta de la casa igual que antes.

**Por eso el stack tiene dos contenedores y no uno.** CoreDNS reenvía por
DNS-over-TLS, donde el servidor se autentica con certificado: un intermediario
ya no puede suplantar a Cloudflare, y si lo intenta la conexión falla de forma
visible en vez de devolver respuestas manipuladas en silencio.

## Decisiones de arquitectura

**Red `bridge`, no `host` ni `macvlan`.**
`macvlan` sería lo ideal (IP propia en la LAN, estadísticas por cliente
perfectas), pero esta máquina sale por **wlan0** y 802.11 no admite varias MAC
por estación. `host` chocaría con systemd-resolved, que ya ocupa el :53.

**Los puertos se publican en IPs concretas, nunca en `0.0.0.0`.**
Resuelve dos cosas a la vez: el :53 deja de competir con el stub de
systemd-resolved (`127.0.0.53`, `127.0.0.54`, `172.17.0.1`) — así que **no hubo
que tocar la configuración DNS del sistema** — y Pi-hole no queda expuesto como
open resolver, algo que importa porque `listeningMode: ALL` permite cualquier
origen.

**Panel en el 8081, no en el 80.** Deja el :80 del host libre para un futuro
reverse proxy.

**Versiones fijadas, no `:latest`.** Pi-hole v6 rompió toda la configuración de
v5; un `pull` a ciegas puede dejar la casa sin DNS. Actualizar es cambiar el tag
a conciencia.

**Sin `NET_ADMIN`.** Esa capability solo hace falta si Pi-hole hace de servidor
DHCP, y aquí el DHCP lo sigue dando el router.

**`cloudflared proxy-dns` no es opción**: Cloudflare eliminó esa función en
cloudflared 2026.2.0.

## Configuración por variables de entorno

Pi-hole v6 recomienda configurar por `FTLCONF_*`, y es lo que hace este stack
reproducible desde git. **Contrapartida: lo que se fija por entorno queda de
solo lectura en la interfaz web.** Para cambiar upstreams, DNSSEC, etc.:

```bash
vim .env          # o docker-compose.yml
docker compose up -d --force-recreate
```

Lo que **sí** se administra desde la web (no está fijado por entorno): listas de
bloqueo, whitelist/blacklist, grupos y clientes.

## Estado verificado

```
dominio normal            github.com        → 140.82.112.3     ✓
anuncio bloqueado         doubleclick.net   → 0.0.0.0          ✓
DNSSEC válido             cloudflare.com    → flags: ... ad    ✓
DNSSEC roto rechazado     dnssec-failed.org → SERVFAIL         ✓
vía Tailscale*            example.com       → responde         ✓
systemd-resolved intacto  host resuelve solo                   ✓
stack jellyfin intacto                                          ✓
```

\* Probado desde un contenedor, cuyo origen es `172.x`: confirma que Pi-hole
responde en la IP de Tailscale, **no** que un peer remoto atraviese el firewall.
Eso depende del paso 1 y hay que comprobarlo desde otro dispositivo del tailnet.

## Por cable desde el 2026-11-14

El equipo salía por **wifi** (`wlan0`) y ahora sale por **cable** (`enp3s0`,
1 Gbps). El cambio resuelve las dos cosas que bloqueaban el proyecto:

- **El broadcast IPv4 llega.** Por wifi el AP del ONT no lo propagaba entre
  estaciones, así que nuestro dnsmasq nunca veía un `DHCPDISCOVER` — ver más
  abajo. Por cable sí.
- **Desaparece el adaptador ath10k como punto de fallo.** El 2026-10-24 se
  colgó: el enlace seguía asociado pero no pasaba nada hacia fuera, y el equipo
  estuvo **11 h 43 min** sin red, con todos los bots reintentando (158 733
  SERVFAIL en 9 horas). Solo se recuperó al reiniciar.

⚠️ **Al cablear, la IP pasó a DHCP (`.201`) y Pi-hole quedó inalcanzable desde
la LAN** sin que se notara, porque por Tailscale seguía respondiendo: los
sockets de Docker seguían atados a una `192.168.100.7` que ya no existía en
ninguna interfaz. Se arregló devolviendo la `.7` como IP fija en `enp3s0`; al
reaparecer la dirección, los sockets revivieron solos sin recrear contenedores.

## ✅ Funcionando desde el 2026-11-14

El DHCP propio reparte por fin. Primera concesión:

```
DHCPREQUEST(enp3s0) 192.168.100.156 98:25:4a:bb:c0:32
DHCPACK(enp3s0)     192.168.100.156 98:25:4a:bb:c0:32 Seldon
  option 6 dns-server  192.168.100.7     ← Pi-hole
  option 3 router      192.168.100.1
```

### La pieza que faltaba: el ONT hace DHCP snooping

Estuvo tres meses sin funcionar por dos causas **encadenadas**, y hasta
separarlas no se vio ninguna:

1. **Por wifi el broadcast IPv4 no llegaba.** El AP del ONT no lo propaga entre
   estaciones. Resuelto al pasar a cable.
2. **Por cable tampoco llegaba... mientras el DHCP del ONT estuviera encendido.**
   El ONT intercepta las tramas de los puertos 67/68 de los clientes y solo las
   entrega a su propio puerto — protección anti-servidor-DHCP-pirata.

Lo que lo demostró: con el DHCP del ONT **activo**, una captura de 7 minutos en
`enp3s0` da **0 paquetes DHCP** mientras sí pasan ARP broadcast de otros
clientes. Con el DHCP del ONT **apagado**, la petición llega al instante.

Las dos variables se cruzaron durante meses: en agosto se apagó el DHCP del ONT
pero estábamos en wifi, donde nada llegaba; en noviembre se pasó a cable pero
con el DHCP del ONT encendido. Solo la combinación **cable + ONT apagado**
funciona.

### Cómo forzar que un cliente pida DHCP

Las pruebas fallaron varias veces por disparar mal la petición:

- `ipconfig /renew` a secas → **unicast** al servidor conocido; nunca sale en
  broadcast y nuestro dnsmasq no lo ve. Hace falta `/release` antes.
- Apagar y encender la wifi en Android → reutiliza la concesión guardada. Hay
  que **olvidar la red**.
- Generar la petición desde el propio servidor (`nmap broadcast-dhcp-discover`)
  → inútil: el broadcast sale por el cable pero no se entrega a los procesos
  que escuchan localmente en esa interfaz.
- **Lo que sí funciona:** desenchufar y enchufar el cable del cliente.

### Nota sobre clientes con VPN corporativa

Un equipo con Zscaler (u otro ZTNA) tuneliza su propio DNS: recibirá
`192.168.100.7` por DHCP pero **no aparecerá en Pi-hole** mientras la VPN esté
conectada. No es un fallo.

## El ONT de Totalplay no deja repartir DNS

El plan original era decirle al router que anunciara `192.168.100.7` como DNS.
No se puede: en el HG8145X6, `LAN → DHCP Server` tiene **`Primary DNS Server` y
`Secondary DNS Server` bloqueados**, en gris, y no hay combinación que los
libere. Se descartó una por una:

- Con `Enable DHCP Relay` **marcado** — el estado de fábrica — siguen en gris.
- Con el relay **desmarcado** y el servidor DHCP activo, siguen en gris.
- Recargando la página a fondo, siguen en gris.

La cuenta usada es `root`, así que no es cuestión de permisos de la interfaz.
La conexión principal es `1_TR069_INTERNET_R_VID_400`: el prefijo `TR069`
indica que Totalplay la gestiona en remoto por CWMP, así que lo más probable es
que el bloqueo venga del ACS del ISP o del firmware que ellos publican.

**De ahí el contenedor `dhcp`.** Si el router no puede decir quién es el DNS de
la casa, el DHCP lo servimos nosotros.

## Puesta en marcha

Los tres pasos van en este orden. El único momento delicado es el 2→3, donde la
red se queda unos segundos sin servidor DHCP; los equipos ya conectados no lo
notan porque conservan su concesión.

**1. IP fija para el servidor.** Sin esto, el equipo dependería para su propia
dirección de un servidor DHCP que es él mismo:

```bash
sudo cp 10-enp3s0-static.network /etc/systemd/network/
sudo systemctl restart systemd-networkd
ip -4 -o addr show enp3s0    # debe decir 192.168.100.7/24, sin "dynamic"
ping -c2 192.168.100.1       # y seguir habiendo salida
```

> `networkctl reload` **no** sirve: en systemd 261 la llamada varlink se queda
> colgada hasta agotar el tiempo y rompe cualquier cadena `&&`. Usar
> `systemctl restart systemd-networkd`.

**2. Quitarle el DHCP al ONT.** En `192.168.100.1` → `LAN` → `DHCP Server`,
desmarcar **`Enable Primary DHCP Server`** y aplicar. Nada más de esa pantalla.

**3. Levantar el nuestro:**

```bash
docker compose up -d dhcp
docker logs -f avoids-dhcp    # se ven los DISCOVER/OFFER/ACK en vivo
```

Para comprobarlo, reconecta la wifi en un móvil y mira que reciba
`192.168.100.7` como DNS. Sus consultas deben aparecer en el panel de Pi-hole
con su IP.

### Volver atrás

```bash
docker compose stop dhcp
sudo rm /etc/systemd/network/10-wlan0-static.network
sudo networkctl reload && sudo networkctl reconfigure wlan0
```

y volver a marcar `Enable Primary DHCP Server` en el ONT.

### Lo que cuesta este montaje

- **Punto único de fallo.** Si este equipo se apaga, la casa se queda sin DNS
  **y** sin repartir direcciones. Antes el ONT hacía de colchón. Se aceptó a
  conciencia a cambio de cubrir la casa entera.
- **Depende de la wifi**, porque este equipo entra por `wlan0`, no por cable.
- ~~Los clientes salen como IP, no como nombre~~ — resuelto, ver
  [Nombres de los equipos](#nombres-de-los-equipos).
- **IPv6 no es un pendiente menor: es el bloqueo principal.** Ver abajo.

## IPv6 deja el DHCP sin efecto

Tras montar el DHCP, ningún cliente lo usaba. La causa no era el firewall, ni
dnsmasq, ni el aislamiento de la wifi — todas se descartaron con capturas. Es
que **los dispositivos no piden IPv4 en absoluto**.

Captura de 5 minutos en `wlan0` durante dos reconexiones completas de un
Android, filtrando DHCP y Router Advertisements:

```
router solicitations:  2     ← el móvil pidiendo red
router advertisements: 2     ← el ONT contestando
paquetes DHCPv4:       0     ← ni uno
```

El teléfono queda con tres direcciones, todas IPv6, ninguna IPv4:

```
fe80::6489:e6ff:fe84:514f
2806:2f0:aee0:3b8:6489:e6ff:fe84:514f
2806:2f0:aee0:3b8:449e:4d69:42f3:565a
```

El ONT le da prefijo por SLAAC y el DNS (`fe80::1`) dentro del propio Router
Advertisement. Con eso Android tiene internet completo y nunca llega a pedir
una dirección IPv4, así que el servidor DHCP —que funciona— no tiene a quién
servir.

**La solución es apagar el IPv6 de la LAN en el ONT** (`LAN → DHCPv6 Server`).
Sin RA no hay `fe80::1` como DNS, y los clientes vuelven a pedir IPv4, que es
donde dnsmasq ya está esperando.

Anunciar nosotros un DNS por IPv6 **no sirve**: el RDNSS viaja dentro del Router
Advertisement del router, no en el DHCPv6. El ONT seguiría anunciando el suyo y
los clientes se quedarían con ambos, usando el que les conviniera — bloqueo
intermitente e imposible de diagnosticar.

### Lo que se descartó por el camino

- **Firewall.** Faltaba `ufw allow in on wlan0 to any port 67 proto udp` y se
  añadió, pero el silencio siguió. Nota: va sin `route`, porque dnsmasq corre
  en `network_mode: host` — al revés que el 53 de Tailscale.
- **Aislamiento de clientes en la wifi.** Descartado: el escaneo ARP ve al resto
  de dispositivos, y la router solicitation del móvil llega a esta interfaz.
- **Que el ONT siguiera repartiendo DHCP.** Descartado: la casilla se quedó
  desmarcada y no la revirtió el ACS.
- **Concesiones viejas.** Ciertas, pero secundarias: el ONT daba 72 h, así que
  los equipos conservan direcciones antiguas mucho tiempo. Reconectar la wifi no
  basta para forzar una petición nueva; hay que *olvidar la red*.

### Si Pi-hole se cae y el host se queda sin resolver

El host se reparte a sí mismo Pi-hole como DNS. Para recuperarlo en el momento,
sin tocar ficheros:

```bash
sudo resolvectl dns wlan0 1.1.1.1
```

## Listas de bloqueo

| Lista | Dominios | Para qué |
|---|---|---|
| StevenBlack/hosts | ~82 k | la de fábrica de Pi-hole |
| HaGeZi **Multi PRO** | ~224 k | anuncios, rastreo y telemetría |
| HaGeZi **TIF Medium** | ~360 k | phishing y malware |
| HaGeZi **DoH** | ~3,5 k | endpoints DNS-over-HTTPS |

**Total: 608 716 dominios únicos.**

Se eligieron así a propósito: una lista generalista buena y una de seguridad,
en vez de amontonar diez que se solapan. Con listas repetidas es imposible saber
cuál rompió un sitio, y el bloqueo no mejora — solo se hace más difícil de
depurar. HaGeZi es hoy el estándar de facto y publica por niveles; **PRO** es el
recomendado para una casa técnica. Si algo se rompe, el escalón de abajo es
`adblock/multi.txt` (Multi NORMAL): se cambia la URL de la lista y se relanza
`pihole -g`.

Formato **adblock** (no `domains`/`wildcard`): es el que HaGeZi recomienda para
Pi-hole.

### Bloqueos manuales

```
(\.|^)calient\.mx$              el corto que sale en los anuncios
(\.|^)caliente\.mx$             el sitio de apuestas
(^|\.)caliente[a-z0-9-]*\.      toda la familia de la marca
(\.|^)orocasino\.mx$            otro casino
(^|\.)downloads77-windows\..*$  PERMITIR — ver abajo
```

**Ojo con las marcas que usan varios dominios.** `caliente.mx` estaba bloqueado
pero **`calientecasino.com.mx` seguía abriendo**: es un dominio distinto, no un
subdominio, así que la regla con `$` no lo alcanzaba. De ahí la tercera regla,
que cubre cualquier dominio cuya etiqueta empiece por `caliente` — incluidas las
variantes que registren mañana.

**Y una regla de PERMITIR.** Los 14 dominios `downloads77-windows.*` con nombres
aleatorios (`my1337jog.run`, `p99nxpivfscyverz.me`…) **no son malware**: todos
son CNAME a `*.rsc.cdn77.org` y uno es `downloads77-windows.nordcdn.com`. Es el
cliente de **NordVPN** usando su mecanismo de resistencia a la censura —
dominios que no parecen suyos a propósito. HaGeZi bloqueaba uno de los 14, y eso
hacía que el cliente fuera dando tumbos por su lista de respaldo: 435 554
consultas en dos meses. La regla de permitir corta ese derroche.

Para quitar una regla:

```bash
docker exec pihole pihole --regex --delete '(\.|^)calient\.mx$'
```

### Verificación de falsos positivos

Tras ampliar las listas se comprobaron bancos mexicanos (Nu, BBVA, Banorte,
Santander), `sat.gob.mx`, `gob.mx`, tus dominios, el stack de Jellyfin
(TMDB, Letterboxd, 1337x, apibay, EZTV, OpenSubtitles, Subdl) y uso diario
(Mercado Libre, Amazon, Netflix, MUBI, WhatsApp, GitHub). **Ninguno bloqueado.**

Cuidado al comprobar: una respuesta vacía **no** significa bloqueo. `harlseldon.com`
y `yts.mx` devuelven vacío, pero también desde Cloudflare — simplemente no tienen
registro A. La comprobación buena es comparar Pi-hole contra un resolver externo,
o mirar el `status` en la base de FTL (1 = gravity, 4 = regex, 2 = permitido).

## Nombres de los equipos

El panel muestra `dell`, `mac-ts`, `halicarnasus`… en vez de IPs. Tres piezas,
y un nombre nuevo hay que tocarlo en las tres:

| Dónde | Qué hace |
|---|---|
| `dnsmasq.conf` → `dhcp-host=MAC,IP,nombre` | cada equipo recibe siempre la misma IP |
| `docker-compose.yml` → `FTLCONF_dns_hosts` | Pi-hole traduce esa IP a un nombre (Query Log, Top clients) |
| Panel → *Group management → Clients* | descripción larga y grupo de bloqueo |

Las IP de Tailscale van con sufijo `-ts`: son el mismo equipo entrando por
otro camino, y por ahí llega la mayor parte del tráfico de los portátiles.

Por qué así y no por MAC: en red `bridge` Pi-hole no ve las MAC de la LAN, solo
IPs. Por eso hacen falta las reservas — sin IP fija, el nombre se perdería al
renovar.

Esto sustituye al **conditional forwarding** hacia el ONT
(`FTLCONF_dns_revServers`), que se quitó: con el DHCP del ONT apagado su tabla
de clientes está vacía, y además generaba ~3 000 consultas por hora a
`168.192.in-addr.arpa` y los avisos de DNSSEC. Tras quitarlo: cero.

Notas:

- **Colisión de hostnames.** El PC y el Android se anunciaban los dos como
  `Seldon`; dnsmasq solo daba el nombre al primero. Las reservas lo resuelven.
- **MAC aleatorias** (segundo dígito 2/6/A/E: `66:…`, `7a:…`, `b2:…`) son la
  "dirección privada" de móviles y Macs. Si el equipo la rota, la reserva deja
  de coincidir: fijar *Dirección privada → Fija* para esta red.
- **`::` no es un equipo**: es Pi-hole mismo, haciendo las consultas internas
  de la validación DNSSEC (`com`, `net`, `org`…).

## IPv6 apagado en el ONT (2026-11-14)

Con el DHCP propio funcionando quedaba una fuga: el ONT seguía anunciándose
como DNS por IPv6 (`fe80::1`, en el Router Advertisement), y ese DNS no filtra:

```
caliente.mx       Pi-hole → 0.0.0.0     ONT por IPv6 → 104.18.43.240
```

Cada equipo recibía los dos servidores y usaba cualquiera — bloqueo
intermitente. Se desmarcó `Enable Route Advertisement` y `Enable DHCPv6 Server`
en `LAN → DHCPv6 Server`. En agosto eso dejó la casa sin red porque nuestro
DHCP aún no llegaba a nadie; ahora los equipos caen a IPv4 y a Pi-hole.

Dos matices para no confundirse al comprobarlo:

- **El ONT sigue respondiendo DNS en `fe80::1`** si le preguntas directamente.
  Lo que se apagó es el *anuncio*: ningún equipo se entera de que existe.
  Por eso `check.sh` lo verifica con una solicitud de router (`rdisc6`), no
  con una consulta DNS.
- **Lo ya aprendido caduca solo.** La ruta IPv6 y el `fe80::1` en la lista de
  DNS de cada equipo duran hasta que vence su vida útil (~30 min) o el equipo
  se reconecta.

⚠️ En agosto este ajuste **volvió solo tras un reinicio del ONT**. `check.sh`
lo vigila.

## Los navegadores se saltaban Pi-hole con DoH

Síntoma: `caliente.mx` estaba bloqueado y **seguía abriendo en el móvil**, con
Tailscale encendido o apagado, daba igual. En el registro de Pi-hole **no había
ni una consulta** de ese dominio.

Causa: **Firefox resuelve por su cuenta con DNS-over-HTTPS**, cifrando las
consultas hacia Cloudflare y saltándose el DNS del sistema. Por eso los
servicios de Android sí pasaban por Pi-hole y lo navegado no. Que Tailscale
estuviera encendido no cambiaba nada: Tailscale decide qué DNS usa el
*sistema*, y Firefox no usa el del sistema.

Lo delató el propio registro — el arranque de DoH sí pasa por el DNS normal:

```
100.112.17.58   cloudflare-dns.com          15 consultas   ← el Android
100.90.4.57     mozilla.cloudflare-dns.com  40 consultas   ← Firefox de escritorio
```

Solución: la lista **`adblock/doh.txt`** de HaGeZi. Si el navegador no alcanza
su endpoint de DoH, se rinde y vuelve al DNS del sistema — a Pi-hole.

⚠️ **NO usar `doh-vpn-proxy-bypass.txt`.** Comprobado: bloquea `tailscale.com`
y `nordvpn.com`, lo que tumbaría el filtrado remoto y el VPN de los torrents.
La `doh.txt` solo toca `dns1/dns2.nordvpn.com` (los DNS de NordVPN, no su
infraestructura — gluetun conecta por IP) y no incluye Tailscale.

Y no nos deja sin resolución a nosotros: el `Corefile` reenvía a `tls://1.1.1.1`
**por IP**, usando `cloudflare-dns.com` solo como `tls_servername` para validar
el certificado. Nunca resuelve ese nombre.

## Ruido de DNSSEC en los avisos

Pi-hole muestra dos avisos recurrentes:

```
limit exceeded: per-query subqueries
validation of 168.192.in-addr.arpa failed: resource limit exceeded
```

Vienen del **conditional forwarding** (`FTLCONF_dns_revServers`): cada búsqueda
inversa de una IP privada genera una consulta a `168.192.in-addr.arpa` — hay 366
registradas — y DNSSEC intenta validar una zona que no está firmada, agotando el
presupuesto de trabajo que dnsmasq impone desde las mitigaciones de KeyTrap
(CVE-2023-50387).

Son avisos, no fallos: no rompen la resolución. Y desaparecen solos al pasar el
DHCP a `dnsmasq`, porque entonces la tabla de clientes del ONT se queda vacía y
el conditional forwarding deja de tener sentido — se quita `revServers` y se
acabó el ruido.

## Tailscale: la tailnet depende de este equipo (2026-12-11)

Toda la tailnet usa `100.90.4.57` como **único** DNS (sin respaldo, a propósito: un segundo
nameserver dejaría que los equipos se saltaran Pi-hole). Si este equipo sale de la tailnet,
cualquier dispositivo con Tailscale encendido se queda sin DNS → "sin internet".

- **2026-12-10 23:02 caducó la clave del nodo** (login del 13 de junio + 180 días). El
  servidor quedó en `NeedsLogin` y la tailnet sin DNS hasta el re-login. Hay que tener
  **Disable key expiry** activado en admin › Machines › omarchy.
- **Pi-hole tiene que poder arrancar sin Tailscale.** El 53 está publicado en `100.90.4.57`;
  si esa IP no existe al arrancar, Docker falla con `cannot assign requested address` y
  Pi-hole no arranca para *nadie* (ni la LAN). Lo evita `90-nonlocal-bind.conf`
  (`net.ipv4.ip_nonlocal_bind=1`):
  `sudo cp 90-nonlocal-bind.conf /etc/sysctl.d/ && sudo sysctl --system`
- **Consultas enmascaradas como `172.30.0.1`.** Cuando tailscaled reaplica su firewall
  después de Docker, su cadena `ts-forward` queda primera en `FORWARD`, marca lo que entra
  por `tailscale0` y `ts-postrouting` lo enmascara: el DNS funciona pero el panel ve todo
  como `172.30.0.1`. Se arregla con `sudo tailscale set --snat-subnet-routes=false`
  (este equipo no anuncia rutas, así que el SNAT no sirve para nada aquí).

`check.sh` vigila las tres cosas en su bloque **Tailscale**.

## Ideas para más adelante

- **Estadísticas por cliente.** En bridge, los clientes de la misma /24 sí
  conservan su IP real; los del tailnet (otra subred) se ven todos como el
  gateway de Docker. Si algún día esta máquina pasa a cable, `macvlan` lo
  arregla del todo.
- **Split-horizon para `vip.harlseldon.com`.** Resolverlo a la IP local haría
  que la familia en casa llegue a Jellyfin sin pasar por el Cloudflare Tunnel
  (menos latencia, y menos tráfico de vídeo por Cloudflare, cuyos ToS §2.8 lo
  desaconsejan). **Requiere antes un reverse proxy local en el 443 con
  certificado válido** — apuntar el nombre a `192.168.100.7` sin eso rompería el
  acceso, porque ahí no hay nada escuchando en 443.
- **Resolución recursiva propia** con unbound, para no depender de Cloudflare.
