# AGENTS.md

Contexto para cualquier agente de codificación (Claude Code, Cursor, Aider, Copilot, etc.) que
trabaje en este repo. Describe el estado y las decisiones de diseño **actuales** — no el
historial de cómo se llegó hasta aquí. Para instrucciones orientadas al usuario final
(instalación, configuración, operación), ver `README.md`; este archivo es el complemento para
quien va a **modificar el repo**.

## Qué es esto

Despliegue de Zabbix **7.0 LTS** vía Docker Compose para un único VPS con un solo operador:
`mysql-server` (MySQL 8.4) + `zabbix-server` + `zabbix-web` (imagen todo-en-uno
`zabbix-web-nginx-mysql`, Nginx + PHP-FPM) + `zabbix-agent2`, todos en una sola red Docker
(`zabbix-net`, subred fija `172.28.55.0/24`), definidos en un único `docker-compose.yml` y un
único `.env`. No es un fork de [`zabbix/zabbix-docker`](https://github.com/zabbix/zabbix-docker)
ni busca tener paridad con él — reusa las mismas imágenes oficiales y las mismas variables de
entorno de esas imágenes, pero la orquestación es deliberadamente más simple (ver tabla más
abajo).

## Diferencias deliberadas frente a `zabbix/zabbix-docker`

| | Repo oficial | Este repo | Por qué |
|---|---|---|---|
| Contraseñas | Docker Secrets (`env_vars/.MYSQL_ROOT_PASSWORD`, etc.) | Variables en un único `.env` | Un solo archivo cumple el objetivo "clonar + `.env` + `up`"; en un VPS de un solo usuario, un `.env` con permisos restrictivos es una amenaza aceptable. |
| Redes | 4 redes segmentadas (frontend/backend/database/tools) | 1 red (`zabbix-net`) | Con 4 contenedores en un solo host, la segmentación no aporta aislamiento real adicional (todo corre bajo el mismo root de Docker). |
| `zabbix-agent2` | `privileged: true` + `pid: host`, detrás de un profile (no arranca por defecto) | Contenedor propio, sin privilegios, activo por defecto | Automonitorizar el stack (MySQL/Nginx/PHP-FPM/Zabbix server) desde el primer `up`, sin exponer el host completo al contenedor. Monitorizar el VPS entero es un segundo agente aparte, fuera de este compose (ver README). |
| Persistencia | Árbol profundo `./zbx_env/` que espeja cada ruta interna del contenedor | Volumen Docker `mysql-data` para el datadir de MySQL + `./data/<servicio>/` plano (bind mounts) para el resto | Ver sección siguiente. |

MySQL 8.4 (build Debian estándar, no `-oracle`) fue elegido sobre MariaDB por ser indistinto en
rendimiento a esta escala y tener el horizonte de soporte LTS vigente más largo; sobre
PostgreSQL+TimescaleDB porque su ventaja real (particionado de tablas de historial/trends) sólo
importa con muchos hosts y retención larga, y migrar exigiría reescribir el init de la BD y la
plantilla nativa de monitorización de base de datos. Ninguna de las dos alternativas se
justifica al tamaño de despliegue objetivo (VPS personal). Cambiar a MariaDB, si algún día
conviene, es sólo cambiar la imagen (`mysql:` → `mariadb:`); las variables `MYSQL_*` y
`docker-entrypoint-initdb.d` son compatibles con ambas.

## Persistencia: volumen `mysql-data` vs. bind mounts en `./data/`

Regla de decisión ya aplicada, a mantener en cambios futuros:

- **Dato operacional puro** (crece/cambia por el uso normal del proceso, el usuario nunca lo
  edita a mano) → **volumen Docker con nombre**. Hoy el único caso es el datadir de MySQL
  (`mysql-data:/var/lib/mysql`, declarado en el `volumes:` de nivel superior de
  `docker-compose.yml`). Motivo: un bind mount aquí ya causó un bug real de permisos (error de
  InnoDB al abrir `#innodb_redo/#ib_redoN`, un mismatch de propiedad); un volumen gestionado por
  Docker fija y mantiene la propiedad internamente, evitando esa clase de problema. También hace
  trivial levantar un stack de pruebas aislado (el volumen queda prefijado por
  `${COMPOSE_PROJECT_NAME}` o por el nombre del directorio del checkout).
- **Personalización que el usuario coloca/edita** (certificados TLS, `alertscripts`,
  `externalscripts`, export NDJSON, modules, enc) → **bind mount en `./data/<servicio>/...`**,
  con el árbol de carpetas **pre-creado y commiteado** en el repo (no generado en el primer
  `up`). Cada una de esas carpetas hoja lleva exactamente dos archivos trackeados:
  - `.gitkeep` (vacío, fuerza a que la carpeta exista tras el clone)
  - `.gitignore` propio con:
    ```
    *
    !.gitkeep
    !.gitignore
    ```
  Al añadir una nueva ruta de este tipo, replica el mismo patrón (no uses el `.gitignore` de
  nivel superior para ignorar `data/` en bloque — ya no existe esa entrada genérica).

`data/caddy/` es la única excepción: no tiene árbol pre-creado (sólo se usa si se activa el
override de Let's Encrypt) y se ignora en bloque desde el `.gitignore` raíz.

## Restricciones técnicas a respetar

- **`zabbix-web` — `nginx/server-common.conf` NO se monta directo en
  `/etc/nginx/includes/server-common.conf`.** Se monta en `/docker-custom/server-common.conf` y
  el `entrypoint:` del servicio lo copia a su sitio real antes de encadenar con el entrypoint
  original de la imagen. Motivo: el entrypoint de la imagen hace `sed -i` sobre ese archivo en
  cada arranque (sustituye `{HTTP_INDEX_FILE}`/`{FCGI_READ_TIMEOUT}`), y un `sed -i` es un
  `rename()` sobre el destino — el kernel lo rechaza con "Resource busy" si el destino es en sí
  un punto de bind-mount de un solo archivo. No revertir a un mount directo en esa ruta.
- **Healthcheck de `zabbix-server` usa `bash` explícito, no `/bin/sh`.** La imagen es Alpine
  (`/bin/sh` = busybox ash, no soporta la sintaxis `exec 3<>/dev/tcp/...`); por eso el `test:`
  invoca `bash -c '...'` explícitamente. `start_period: 240s` es intencional: la primera vez que
  arranca con la BD vacía, `zabbix-server` importa el schema completo antes de abrir el puerto
  10051 (medido ~174s en un VPS de 2 GB) — no lo bajes sin motivo, o el primer `up` fallará con
  `dependency failed to start` en máquinas más lentas.
- **La subred de `zabbix-net` (`172.28.55.0/24`) está fijada a propósito** y referenciada por
  IP en `nginx/server-common.conf` (los `allow` de los bloques `/nginx-status` y
  `/status`/`/ping`, que permiten a `zabbix-agent2` leer esos endpoints). Si cambias la subred
  en `docker-compose.yml`, actualiza también esos `allow` — si no, `zabbix-agent2` deja de poder
  leer las métricas de Nginx/PHP-FPM.
- **`COMPOSE_PROJECT_NAME` sólo vive dentro de `.env`.** Lo lee `docker compose` (para prefijar
  nombres de volumen/red/contenedor), no el shell del usuario. Cualquier script o snippet de
  documentación que necesite ese valor debe leerlo de `.env` directamente
  (`grep -E '^COMPOSE_PROJECT_NAME=' .env`), nunca asumir `${COMPOSE_PROJECT_NAME}` como
  variable de entorno ya exportada.
- **Convención `.env.example` vs. `env_vars/*.env.example`**: una variable va en `.env.example`
  sólo si es obligatoria (sin default) o tiene un default no vacío que de verdad se usa. El
  tuning avanzado/opcional (todo lo que en `docker-compose.yml` aparece como `${VAR:-}`, default
  vacío) se documenta aparte en `env_vars/<servicio>.env.example`, no en `.env.example`. El job
  `lint` del CI (ver más abajo) hace cumplir esto automáticamente — si añades una variable
  requerida a `docker-compose.yml` y no la documentas en `.env.example`, el CI falla.
- **`scripts/generate-certs.sh` deja `ssl.crt`/`ssl.key` en `600` por defecto** (seguro, sólo el
  usuario que los generó puede leerlos) — esto NO es específico de Docker rootless: la imagen
  `zabbix-web-nginx-mysql` corre siempre como el usuario `zabbix` sin privilegios (`USER 1997`
  en su Dockerfile, grupo `zabbix` GID 1995), en cualquier instalación de Docker, así que con
  `600` el contenedor no puede leer la clave y `zabbix-web` falla con `Permission denied` al
  arrancar. La variable de entorno `RELAX_SSL_PERMS=1` hace que el script use `644` en su lugar
  (legible por cualquier usuario del host) — es lo que hace falta para que el certificado
  autogenerado funcione de verdad; queda como opt-in explícito en vez de comportamiento por
  defecto silencioso. Cualquier documentación o script que invoque `generate-certs.sh` para un
  certificado que realmente se vaya a usar (no sólo para inspeccionar el archivo) debe incluir
  `RELAX_SSL_PERMS=1`.
- **`zabbix-agent2` corre en modo pasivo y activo a la vez** en cuanto se le pasa
  `ZBX_SERVER_HOST` (efecto del propio entrypoint de la imagen, no configuración explícita de
  este repo): además de `Server=` (pasivo) fija automáticamente `ServerActive=` al mismo host.
  No es un bug a "arreglar" — es el comportamiento esperado de la imagen oficial.

## CI (`.github/workflows/ci.yml`)

Dos jobs, `lint` → `smoke-test` (needs: lint), en `push`/`pull_request` a `main`,
`permissions: contents: read` (ningún paso escribe nada).

- `lint`: `docker compose config --quiet`, `shellcheck` sobre `scripts/generate-certs.sh` y
  `mysql-init/01-create-zbx-monitor-user.sh`, el chequeo de consistencia
  `.env.example`↔`docker-compose.yml` descrito arriba, y `gitleaks` (CLI oficial vía
  `docker run`, no la Action de marketplace — evita requerir permisos de escritura sobre
  PRs/checks) escaneando árbol de trabajo + todo el historial de git.
- `smoke-test`: construye un `.env` desechable desde `.env.example` (sólo sustituye
  `MYSQL_PASSWORD`/`MYSQL_MONITOR_PASSWORD`, las dos variables sin default), genera certificados,
  `docker compose up -d --wait --wait-timeout 420`, y un `curl -f http://localhost/` (la home,
  no `/ping` — ese endpoint está restringido por IP a la subred interna y un curl desde el host
  del runner llega vía NAT del puerto publicado, no por loopback real). Vuelca logs y hace
  `down -v` siempre al terminar.

Al modificar `docker-compose.yml`, `.env.example` o los scripts, corre mentalmente (o
localmente) estos mismos chequeos antes de asumir que un cambio es correcto.

## Flujo de trabajo con git

**El usuario ejecuta `git commit`/`push`/`branch`/`merge`/PRs por su cuenta** 
Un agente que trabaje aquí debe limitarse a editar archivos y, si corresponde,
imprimir los comandos exactos a ejecutar — nunca correr esas operaciones de git directamente.
Comandos de git de sólo lectura (`status`, `diff`, `log`, `show`) sí son seguros de ejecutar
para inspeccionar estado.

## Idioma

Todo el repo (README, comentarios de código, mensajes de commit) está en **español**. Mantén
ese idioma en cualquier documentación o comentario nuevo, salvo que el usuario pida lo
contrario.
