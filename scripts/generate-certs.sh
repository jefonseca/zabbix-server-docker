#!/bin/bash
# Genera un certificado autofirmado (snake-oil) + dhparam para el frontend HTTPS de Zabbix,
# si no existen ya. Pensado para exponerse detrás de Cloudflare / cloudflared (que ya se
# encargan del TLS público), donde un certificado autofirmado en el origen es suficiente.
#
# Uso:
#   ./scripts/generate-certs.sh                  # genera sólo si faltan, permisos 600 (seguro)
#   ./scripts/generate-certs.sh --force           # regenera aunque ya existan
#   ./scripts/generate-certs.sh --dhparam-only    # sólo dhparam.pem, no toca ssl.crt/ssl.key
#   CERT_CN=zabbix.midominio.com ./scripts/generate-certs.sh
#   RELAX_SSL_PERMS=1 ./scripts/generate-certs.sh # ssl.crt/ssl.key en 644 en vez de 600
#
# Sobre RELAX_SSL_PERMS: por defecto ssl.crt/ssl.key quedan en 600 (sólo el usuario que los
# generó puede leerlos) — el modo seguro. OJO: la imagen oficial zabbix-web-nginx-mysql corre
# como el usuario "zabbix" sin privilegios (UID 1997, grupo GID 1995), no como root — esto es
# así en cualquier instalación de Docker, no sólo en modo rootless. Con 600, ese proceso no
# podrá leer la clave y zabbix-web fallará al arrancar con "Permission denied". Para que
# funcione hace falta relajar los permisos explícitamente:
#   RELAX_SSL_PERMS=1 ./scripts/generate-certs.sh
# lo que deja ssl.crt/ssl.key en 644 (legibles por cualquier usuario del host). Es una decisión
# deliberadamente explícita y visible (variable de entorno, no el default silencioso) en vez de
# relajar los permisos automáticamente sin que el usuario lo pida.
#
# Si en vez de esto prefieres un certificado real (comprado, o un Origin Certificate de
# Cloudflare — ver sección HTTPS del README), coloca tu ssl.crt / ssl.key a mano en
# data/nginx/ssl/ y usa --dhparam-only para generar sólo el dhparam.pem (Cloudflare no lo
# provee) — ese modo también aplica el mismo tratamiento de permisos a los archivos que hayas
# puesto tú. Para Let's Encrypt automático ver docker-compose.override.yml.example.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SSL_DIR="${SCRIPT_DIR}/../data/nginx/ssl"
CERT_CN="${CERT_CN:-zabbix.local}"
RELAX_SSL_PERMS="${RELAX_SSL_PERMS:-0}"
FORCE=0
DHPARAM_ONLY=0

case "${1:-}" in
    --force) FORCE=1 ;;
    --dhparam-only) DHPARAM_ONLY=1 ;;
esac

mkdir -p "${SSL_DIR}"

if [[ "${DHPARAM_ONLY}" -eq 1 ]]; then
    echo "Modo --dhparam-only: no se toca ssl.crt/ssl.key."
elif [[ -f "${SSL_DIR}/ssl.crt" && -f "${SSL_DIR}/ssl.key" && "${FORCE}" -eq 0 ]]; then
    echo "Ya existen ${SSL_DIR}/ssl.crt y ssl.key, no se regeneran (usa --force para forzar)."
else
    echo "Generando certificado autofirmado (CN=${CERT_CN})..."
    openssl req -x509 -nodes -newkey rsa:2048 -days 3650 \
        -keyout "${SSL_DIR}/ssl.key" -out "${SSL_DIR}/ssl.crt" \
        -subj "/CN=${CERT_CN}"
fi

# Se aplica siempre (recién generado o puesto a mano), tanto si hubo --dhparam-only como si no,
# para que el estado de los permisos sea predecible sin importar el historial de ejecuciones.
if [[ "${RELAX_SSL_PERMS}" == "1" ]]; then
    echo "⚠️  RELAX_SSL_PERMS=1: ssl.crt/ssl.key en 644 (legibles por cualquier usuario del host)."
    [[ -f "${SSL_DIR}/ssl.crt" ]] && chmod 644 "${SSL_DIR}/ssl.crt"
    [[ -f "${SSL_DIR}/ssl.key" ]] && chmod 644 "${SSL_DIR}/ssl.key"
else
    [[ -f "${SSL_DIR}/ssl.crt" ]] && chmod 600 "${SSL_DIR}/ssl.crt"
    [[ -f "${SSL_DIR}/ssl.key" ]] && chmod 600 "${SSL_DIR}/ssl.key"
fi

if [[ -f "${SSL_DIR}/dhparam.pem" && "${FORCE}" -eq 0 ]]; then
    echo "Ya existe ${SSL_DIR}/dhparam.pem, no se regenera (usa --force para forzar)."
else
    echo "Generando dhparam (2048 bits, puede tardar un poco)..."
    openssl dhparam -out "${SSL_DIR}/dhparam.pem" 2048
fi

echo "Listo. Certificados en ${SSL_DIR}"
if [[ "${RELAX_SSL_PERMS}" != "1" ]]; then
    echo "Aviso: permisos 600 (seguro) — zabbix-web (UID 1997, sin privilegios) probablemente"
    echo "NO podrá leer ssl.crt/ssl.key así. Si vas a arrancar el stack con este certificado, vuelve a"
    echo "correr con RELAX_SSL_PERMS=1, o dale acceso de lectura al UID 1997/GID 1995 tú mismo."
fi
