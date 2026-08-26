# zabbix-server-docker

[![CI](https://github.com/jefonseca/zabbix-server-docker/actions/workflows/ci.yml/badge.svg)](https://github.com/jefonseca/zabbix-server-docker/actions/workflows/ci.yml)

Zabbix Server **7.0 LTS** + MySQL 8.4 + frontend Nginx/PHP-FPM, listo para desplegar en un VPS
con `git clone` + `.env` + `docker compose up -d`. Pensado para un único VPS con un solo
operador — no para un despliegue organizacional grande (ver [`AGENTS.md`](AGENTS.md) si buscas
el razonamiento detrás de esa y otras decisiones de arquitectura).

## Características

- Stack completo en un único `docker-compose.yml`: `mysql-server`, `zabbix-server`, `zabbix-web`
  (Nginx + PHP-FPM en una sola imagen) y `zabbix-agent2`.
- Automonitorización del propio stack desde el primer `up` (MySQL, Nginx, PHP-FPM y Zabbix
  server), con plantillas nativas de Zabbix.
- HTTPS en tres modos: autofirmado por defecto, Origin Certificate de Cloudflare, o Let's
  Encrypt automático vía Caddy — sin tocar el compose base.
- Defaults de memoria ajustados a un VPS de 2 GB dedicado, con tabla de escalado a 4/8 GB.
- Datos operacionales de MySQL en un volumen Docker con nombre; el resto de personalización
  (certificados, scripts) en `./data/`, con el árbol ya creado y listo para usar.
- CI en GitHub Actions: valida el compose, pasa `shellcheck`, escanea secretos y levanta el
  stack completo en cada push/PR.

## Requisitos

- Docker Engine + el plugin `docker compose` (Compose v2).
- `openssl` en el host (para generar el certificado autofirmado inicial).
- Puertos 80 y 443 libres en el VPS (o cámbialos en `.env` / vía override).

## Instalación rápida

```bash
sudo git clone <url-de-este-repo> /opt/zabbix
cd /opt/zabbix

cp .env.example .env
nano .env   # cambia los 2 campos marcados ⚠️ OBLIGATORIO: MYSQL_PASSWORD, MYSQL_MONITOR_PASSWORD

./scripts/generate-certs.sh   # certificado autofirmado para HTTPS (ver sección HTTPS)

docker compose up -d
docker compose ps             # espera a que mysql-server y zabbix-server estén "healthy"
```

Abre `https://<ip-o-dominio>/` (el navegador avisará por el certificado autofirmado, es
normal). Login inicial: `Admin` / `zabbix` — cámbialo enseguida.

> **El primer arranque tarda 2-4 minutos** — `zabbix-server` importa el schema completo de la
> base de datos (miles de sentencias SQL) antes de quedar `healthy`. Es normal ver
> `(health: starting)` en `docker compose ps` durante ese rato; en reinicios posteriores arranca
> en segundos. Si ves `dependency failed to start` en un VPS lento, vuelve a correr
> `docker compose up -d` — el import sigue en segundo plano y termina bien.

## Estructura del repo

```
docker-compose.yml                      # stack base
docker-compose.override.yml.example     # plantilla de variaciones (copiar a .override.yml)
.env.example                            # plantilla de variables (copiar a .env)
env_vars/                               # tuning avanzado opcional por servicio
nginx/server-common.conf                # config nginx montada sobre la imagen
mysql-init/01-create-zbx-monitor-user.sh
caddy/Caddyfile.example                 # plantilla para el modo Let's Encrypt
scripts/generate-certs.sh
data/                                   # personalización persistente (certificados, scripts...)
```

El datadir de MySQL no está en `data/`: vive en el volumen Docker `mysql-data`.

## Configuración

### Variables obligatorias

Sólo dos, marcadas `⚠️ OBLIGATORIO` en `.env.example`: `MYSQL_PASSWORD` y
`MYSQL_MONITOR_PASSWORD`. El resto ya trae defaults razonables.

### Sobre `MYSQL_ROOT_PASSWORD`

Es opcional — Zabbix no la necesita para nada, sólo la usa internamente
`mysql-init/01-create-zbx-monitor-user.sh` para crear el usuario de monitorización. Por
defecto, `MYSQL_RANDOM_ROOT_PASSWORD=yes` hace que MySQL genere una al azar en el primer
arranque (queda una vez en el log: `docker compose logs mysql-server | grep "GENERATED ROOT
PASSWORD"`). Si prefieres fijarla tú:

```bash
# En .env, antes del primer "docker compose up -d":
MYSQL_ROOT_PASSWORD=tu-contraseña
#MYSQL_RANDOM_ROOT_PASSWORD=yes   # coméntala o bórrala — si dejas las dos, la aleatoria gana
```

Para entrar como root:

```bash
docker compose exec mysql-server mysql -uroot -p"$MYSQL_ROOT_PASSWORD"
```

### Sizing de memoria

Los defaults asumen un VPS **dedicado** de **2 GB de RAM**. Para VPS más grandes, sube estas
variables en `.env` (no hace falta tocar el compose):

| Variable | 2 GB (default) | 4 GB | 8 GB |
|---|---|---|---|
| `MYSQL_INNODB_BUFFER_POOL_SIZE` | 512M | 1G | 2G |
| `MYSQL_MEM_LIMIT` | 896m | 1536m | 3g |
| `ZABBIX_SERVER_MEM_LIMIT` | 320m | 512m | 768m |
| `PHP_FPM_PM_MAX_CHILDREN` | 8 | 16 | 32 |
| `PHP_FPM_PM_START_SERVERS` | 2 | 4 | 8 |
| `PHP_FPM_PM_MIN_SPARE_SERVERS` | 2 | 3 | 6 |
| `PHP_FPM_PM_MAX_SPARE_SERVERS` | 4 | 8 | 16 |
| `ZABBIX_WEB_MEM_LIMIT` | 384m | 640m | 1024m |
| `ZABBIX_AGENT_MEM_LIMIT` | 96m | 128m | 192m |
| **Total límites** | **~1.7 GB (83%)** | **~2.8 GB (69%)** | **~4.9 GB (61%)** |

Si tu VPS no es dedicado, baja estos valores en proporción al resto de la carga. Confirma el
consumo real tras el primer arranque con `docker compose stats`.

### Tuning avanzado (`env_vars/`)

Las imágenes oficiales de Zabbix soportan muchísimas variables de entorno adicionales
(`zabbix_server.conf`, PHP-FPM, `zabbix_agent2.conf`) sin editar configuración a mano. Cada
servicio carga opcionalmente `env_vars/<servicio>.env`:

```bash
cp env_vars/zabbix-server.env.example env_vars/zabbix-server.env
nano env_vars/zabbix-server.env   # descomenta lo que necesites
docker compose up -d zabbix-server
```

Disponibles: `env_vars/{zabbix-server,zabbix-web,zabbix-agent2,mysql}.env.example`, cada uno
con la lista completa de variables soportadas por categoría. Ejemplos: TLS servidor↔agente,
HashiCorp Vault, alta disponibilidad y export a NDJSON (`zabbix-server`); límites de PHP y
restricción de acceso por IP (`zabbix-web`); TLS agente↔servidor y `DenyKey`/`AllowKey`
(`zabbix-agent2`).

**Scripts custom** (`alertscripts`/`externalscripts`): no necesitan nada de lo anterior, ya
funcionan desde el primer `up` — copia tus scripts a `./data/zabbix/alertscripts/` o
`./data/zabbix/externalscripts/` y referéncialos por nombre desde Zabbix.

### `docker-compose.override.yml`: variaciones sin tocar el compose base

```bash
cp docker-compose.override.yml.example docker-compose.override.yml
nano docker-compose.override.yml
```

Compose lo aplica automáticamente en cada `up`. Ojo: las claves tipo lista (`ports`, `volumes`,
`profiles`...) se **reemplazan por completo**, no se concatenan.

## HTTPS

Por defecto `zabbix-web` publica 80/443 con un certificado autofirmado generado por
`scripts/generate-certs.sh` en `data/nginx/ssl/` — pensado para exponerse detrás de
**Cloudflare/cloudflared**, que ya se encarga del TLS público.

- **Certificado propio (comprado, u otra CA)**: sustituye a mano
  `data/nginx/ssl/{ssl.crt,ssl.key,dhparam.pem}` y `docker compose restart zabbix-web`.

- **Origin Certificate de Cloudflare** (recomendado si ya usas Cloudflare delante):
  1. Dashboard de Cloudflare → **SSL/TLS → Origin Server → Create Certificate** (defaults: RSA
     2048, 15 años).
  2. Guarda el resultado como `data/nginx/ssl/ssl.crt` y `data/nginx/ssl/ssl.key`.
  3. Cloudflare no entrega `dhparam.pem` — genera sólo ese archivo:
     `./scripts/generate-certs.sh --dhparam-only`
  4. Pon el modo SSL/TLS en **Full (strict)** y `docker compose restart zabbix-web`.

- **Let's Encrypt automático** (sin pasar por Cloudflare): un contenedor Caddy delante de
  `zabbix-web` obtiene el certificado (reto HTTP-01) y lo renueva solo.

  **Antes de empezar:**
  - Dominio/subdominio con registro **A**/**AAAA** apuntando a la IP del VPS.
  - Puerto **80 alcanzable desde internet** (firewall del proveedor y del VPS:
    `ufw allow 80,443/tcp`).
  - Si el dominio está en Cloudflare, ponlo en **"DNS only"** (nube gris) mientras dure la
    validación — el proxy naranja intercepta el puerto 80 y el reto nunca llega a Caddy.
  - Este modo es alternativo al de Cloudflare (no se combinan): `zabbix-web` deja de exponer
    80/443 directamente, así que el certificado autofirmado deja de usarse.

  **Pasos:**
  1. `cp caddy/Caddyfile.example caddy/Caddyfile` y edita el dominio real (y opcionalmente el
     email para avisos de renovación).
  2. `cp docker-compose.override.yml.example docker-compose.override.yml` y descomenta el
     **Ejemplo 3** completo.
  3. `docker compose up -d` — sigue el proceso con `docker compose logs -f caddy` (busca
     `certificate obtained successfully`).
  4. Entra por `https://tu-dominio.com` con un certificado real, sin avisos del navegador.

  Renovación automática, sin cron. Si el reto HTTP-01 falla, revisa (en orden): propagación DNS
  (`dig +short tu-dominio.com`), firewall del puerto 80, y que el proxy de Cloudflare esté
  realmente desactivado sobre ese registro.

## Monitorización

### El agente incluido (`zabbix-agent2`)

Viene activo por defecto, en la misma red que el resto. Verás `cannot process heartbeat from
host "zabbix-agent": host not found` en el log de `zabbix-server` hasta que reconfigures el
host precreado **"Zabbix server"** (no crees uno nuevo):

1. **Data collection → Hosts → "Zabbix server" → Host**: cambia *Host name* a
   `${COMPOSE_PROJECT_NAME:-zabbix}-agent` (con los defaults, `zabbix-agent`) — debe coincidir
   exacto con `ZBX_HOSTNAME` en `docker-compose.yml`.
2. **Interfaces**: cambia la interfaz *Agent* de IP `127.0.0.1` a DNS name `zabbix-agent2`,
   puerto `10050`, modo **Connect to: DNS**.
3. **Templates**: quita **"Linux by Zabbix agent"** (mide el contenedor del agente, no el VPS —
   para eso ver la siguiente sección) y añade:

   | Servicio | Plantilla | Macros |
   |---|---|---|
   | Nginx | `Nginx by Zabbix agent` | `{$NGINX.STUB_STATUS.HOST}=zabbix-web`, `{$NGINX.STUB_STATUS.PORT}=8080`, `{$NGINX.STUB_STATUS.PATH}=nginx-status` |
   | PHP-FPM | `PHP-FPM by Zabbix agent` | `{$PHP_FPM.HOST}=zabbix-web`, `{$PHP_FPM.PORT}=8080` |
   | MySQL | `MySQL by Zabbix agent 2` | `{$MYSQL.DSN}=tcp://mysql-server:3306`, `{$MYSQL.USER}=zbx_monitor`, `{$MYSQL.PASSWORD}=<tu MYSQL_MONITOR_PASSWORD>` |

   (El conteo de procesos de PHP-FPM no se puebla — corre en un contenedor distinto al del
   agente, sin PID namespace compartido. Es una limitación conocida, no un error de config.)

### El VPS y Docker (agente aparte, fuera de este stack)

`zabbix-agent2` corre sin privilegios y no ve el host — para CPU/disco/red reales del VPS o el
estado de Docker, instala un **segundo `zabbix-agent2` directamente en el host** (paquete nativo
de Zabbix, o un contenedor con `network_mode: host`, fuera de este `docker-compose.yml`).

Conéctalo en **modo activo** contra el puerto `${ZABBIX_SERVER_PORT:-10051}` ya publicado:

```
Hostname=<algo-distinto-de-zabbix-agent>
ServerActive=127.0.0.1:10051
```

Plantillas:
- **"Linux by Zabbix agent active"** (la variante *active*, no la pasiva).
- **"Docker by Zabbix agent 2"** — lee `/var/run/docker.sock` vía
  `Plugins.Docker.Endpoint`. Esta plantilla **no tiene variante activa** y usa descubrimiento
  automático (LLD): cambiar el tipo de los ítems ya creados no basta, las reglas de
  descubrimiento (y los ítems que generen a futuro) seguirían siendo pasivas. Clona la
  plantilla entera en vez de tocar el host:
  1. **Data collection → Templates** → "Docker by Zabbix agent 2" → **Clone**.
  2. En el clon, **Items** → selecciona todos → **Mass update → Type → Zabbix agent (active)**
     (deja los *Dependent item* como están).
  3. **Discovery** → en cada regla, cambia su propio *Type* a **Zabbix agent (active)** y repite
     el mass-update sobre sus **Item prototypes**.
  4. Enlaza el clon al host, no el original.

  **Acceso al socket**: el agente necesita leer `/var/run/docker.sock` (`root:docker`). Como
  paquete nativo: `sudo usermod -aG docker zabbix` y reinicia el servicio. Como contenedor:
  monta el socket y usa `--group-add` con el GID de `docker` del host.

## Operación

### Comandos útiles

```bash
docker compose logs -f zabbix-server   # logs de un servicio
docker compose ps                      # estado / healthchecks
docker compose down                    # parar (los datos en data/ y el volumen mysql-data persisten)
docker compose down -v                 # parar Y borrar el volumen mysql-data (reset de la BD)
docker volume ls | grep mysql-data      # localiza el volumen de datos de MySQL
docker compose --env-file .env config  # validar el YAML resuelto
```

### Actualizar la versión de Zabbix

```bash
# Cambia ZBX_VERSION en .env (p.ej. a un patch concreto como alpine-7.0.11) y:
docker compose pull
docker compose up -d
```

### Mover el stack a otra ruta/servidor

`./data/` viaja con el repo (rutas relativas), pero el datadir de MySQL vive en el volumen
`mysql-data` y hay que empaquetarlo aparte:

```bash
docker compose down
PROJECT="$(grep -E '^COMPOSE_PROJECT_NAME=' .env | cut -d= -f2)"; PROJECT="${PROJECT:-zabbix}"

mkdir -p backup
docker run --rm -v "${PROJECT}_mysql-data:/from:ro" -v "$(pwd)/backup":/to \
  alpine tar czf /to/mysql-data.tar.gz -C /from .

mv /opt/zabbix /nueva/ruta/zabbix   # o rsync a otro servidor
cd /nueva/ruta/zabbix

docker volume create "${PROJECT}_mysql-data"
docker run --rm -v "${PROJECT}_mysql-data:/to" -v "$(pwd)/backup":/from:ro \
  alpine tar xzf /from/mysql-data.tar.gz -C /to

docker compose up -d
```

### Actualizando desde una versión anterior (MySQL en bind mount)

Si tu despliegue usa una versión de este repo previa a que `mysql-data` fuera un volumen
Docker (`./data/mysql` como bind mount), migra una sola vez:

```bash
git pull
docker compose down

PROJECT="$(grep -E '^COMPOSE_PROJECT_NAME=' .env | cut -d= -f2)"; PROJECT="${PROJECT:-zabbix}"
docker run --rm -v "$(pwd)/data/mysql":/from:ro -v "${PROJECT}_mysql-data":/to \
  alpine sh -c 'cp -a /from/. /to/'

docker compose up -d
docker compose ps   # confirma "healthy" y que tu historial/config siguen en el frontend

sudo rm -rf ./data/mysql   # sólo cuando confirmes que todo funciona
```

### Entorno de pruebas local

Clona el repo en un directorio aparte — `./data/` y el volumen `mysql-data` quedan aislados de
cualquier despliegue real en la misma máquina automáticamente:

```bash
git clone <url-de-este-repo> /opt/zabbix-test
cd /opt/zabbix-test
cp .env.example .env
./scripts/generate-certs.sh
docker compose up -d
```

Reset de la base de datos: `docker compose down -v`. Para limpiar también todo lo generado
durante las pruebas (`.env`, certificados, overrides):

```bash
git clean -Xdn   # vista previa
git clean -Xdf   # borra de verdad todo lo ignorado
```

## CI

Cada `push`/`pull request` a `main` corre [`.github/workflows/ci.yml`](.github/workflows/ci.yml):
valida el `docker-compose.yml`, pasa `shellcheck`, comprueba que `.env.example` esté
sincronizado, escanea secretos con `gitleaks`, y levanta el stack completo hasta confirmar que
responde por HTTP.

## Más allá de este README

[`AGENTS.md`](AGENTS.md) documenta el razonamiento detrás de las decisiones de arquitectura
(por qué MySQL 8.4, por qué un volumen sólo para MySQL, diferencias frente a
`zabbix/zabbix-docker`) y las restricciones técnicas a respetar al modificar el repo — útil
tanto para colaboradores humanos como para agentes de codificación.
