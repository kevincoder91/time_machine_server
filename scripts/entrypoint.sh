#!/bin/bash
# ==============================================================================
# Time Machine Server – Script de Inicialización (entrypoint.sh)
# ==============================================================================
# Ejecutado como PID 1 (vía dumb-init) al iniciar el contenedor.
# Realiza las siguientes tareas:
#   1. Valida variables de entorno
#   2. Genera smb.conf a partir de la plantilla
#   3. Procesa el archivo de servicio Avahi
#   4. Crea el usuario del sistema Linux
#   5. Configura la contraseña Samba del usuario
#   6. Ajusta permisos del directorio de backup
#   7. Valida smb.conf con testparm
#   8. Inicia Avahi (opcional), nmbd y smbd
# ==============================================================================

set -euo pipefail

# ==============================================================================
# Colores para logging legible en 'docker logs'
# ==============================================================================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'  # No Color

log()    { echo -e "${GREEN}[INFO ]${NC} $(date '+%H:%M:%S') $*"; }
warn()   { echo -e "${YELLOW}[WARN ]${NC} $(date '+%H:%M:%S') $*"; }
error()  { echo -e "${RED}[ERROR]${NC} $(date '+%H:%M:%S') $*" >&2; }
header() { echo -e "${CYAN}[=====]${NC} $*"; }
step()   { echo -e "${BLUE}[ >>> ]${NC} $*"; }

# ==============================================================================
# Banner de inicio
# ==============================================================================
echo ""
header "======================================================"
header "   Time Machine Server – Iniciando"
header "======================================================"
echo ""

# ==============================================================================
# 1. Leer y validar variables de entorno
# ==============================================================================
step "Leyendo configuración desde variables de entorno..."

TM_USERNAME="${TM_USERNAME:-timemachine}"
TM_PASSWORD="${TM_PASSWORD:-ChangeMeNow123!}"
TM_SHARE_NAME="${TM_SHARE_NAME:-TimeMachine}"
TM_SERVER_NAME="${TM_SERVER_NAME:-RPi-TimeMachine}"
TM_VOLUME_SIZE_LIMIT="${TM_VOLUME_SIZE_LIMIT:-0}"
AVAHI_ENABLED="${AVAHI_ENABLED:-true}"

# Validar campos obligatorios
if [ -z "$TM_USERNAME" ]; then
    error "TM_USERNAME no puede estar vacío."
    exit 1
fi

if [ -z "$TM_PASSWORD" ]; then
    error "TM_PASSWORD no puede estar vacío."
    exit 1
fi

# Advertir si se usa la contraseña por defecto
if [ "$TM_PASSWORD" = "ChangeMeNow123!" ]; then
    warn "¡Estás usando la contraseña por defecto! Cambia TM_PASSWORD en tu archivo .env"
fi

# Validar longitud del nombre NetBIOS (máx. 15 caracteres)
if [ ${#TM_SERVER_NAME} -gt 15 ]; then
    warn "TM_SERVER_NAME '${TM_SERVER_NAME}' tiene más de 15 caracteres. NetBIOS lo truncará."
fi

log "Usuario      : ${TM_USERNAME}"
log "Share        : ${TM_SHARE_NAME}"
log "Servidor     : ${TM_SERVER_NAME}"
log "Límite (GB)  : ${TM_VOLUME_SIZE_LIMIT} (0 = sin límite)"
log "Avahi        : ${AVAHI_ENABLED}"

# ==============================================================================
# 2. Convertir límite de GB a bytes para smb.conf
# ==============================================================================
step "Calculando límite de almacenamiento..."

if echo "$TM_VOLUME_SIZE_LIMIT" | grep -qE '^[0-9]+$' && [ "$TM_VOLUME_SIZE_LIMIT" -gt 0 ]; then
    TM_MAX_SIZE_BYTES=$(( TM_VOLUME_SIZE_LIMIT * 1024 * 1024 * 1024 ))
    log "Límite configurado: ${TM_VOLUME_SIZE_LIMIT} GB = ${TM_MAX_SIZE_BYTES} bytes"
else
    TM_MAX_SIZE_BYTES=0
    log "Sin límite de almacenamiento (fruit:time machine max size = 0)"
fi

# ==============================================================================
# 3. Generar smb.conf desde la plantilla
# ==============================================================================
step "Generando /etc/samba/smb.conf desde plantilla..."

if [ ! -f /etc/samba/smb.conf.template ]; then
    error "Plantilla /etc/samba/smb.conf.template no encontrada."
    exit 1
fi

cp /etc/samba/smb.conf.template /etc/samba/smb.conf

# Reemplazar todos los marcadores con sus valores reales
sed -i "s|{{TM_USERNAME}}|${TM_USERNAME}|g"         /etc/samba/smb.conf
sed -i "s|{{TM_SHARE_NAME}}|${TM_SHARE_NAME}|g"     /etc/samba/smb.conf
sed -i "s|{{TM_SERVER_NAME}}|${TM_SERVER_NAME}|g"   /etc/samba/smb.conf
sed -i "s|{{TM_MAX_SIZE_BYTES}}|${TM_MAX_SIZE_BYTES}|g" /etc/samba/smb.conf

log "smb.conf generado correctamente."

# ==============================================================================
# 4. Procesar archivo de servicio Avahi
# ==============================================================================
step "Configurando archivo de servicio Avahi..."

AVAHI_SERVICE=/etc/avahi/services/timemachine.service
if [ -f "$AVAHI_SERVICE" ]; then
    sed -i "s|{{TM_SHARE_NAME}}|${TM_SHARE_NAME}|g"   "$AVAHI_SERVICE"
    sed -i "s|{{TM_SERVER_NAME}}|${TM_SERVER_NAME}|g"  "$AVAHI_SERVICE"
    log "Archivo Avahi procesado: ${AVAHI_SERVICE}"
else
    warn "Archivo Avahi no encontrado: ${AVAHI_SERVICE}. Auto-descubrimiento mDNS no disponible."
fi

# ==============================================================================
# 5. Crear usuario del sistema Linux
# ==============================================================================
step "Configurando usuario del sistema '${TM_USERNAME}'..."

if ! id "${TM_USERNAME}" &>/dev/null; then
    useradd \
        --no-create-home \
        --shell /usr/sbin/nologin \
        --system \
        "${TM_USERNAME}"
    log "Usuario del sistema '${TM_USERNAME}' creado."
else
    log "Usuario del sistema '${TM_USERNAME}' ya existe."
fi

# ==============================================================================
# 6. Configurar contraseña Samba del usuario
# ==============================================================================
step "Configurando contraseña Samba para '${TM_USERNAME}'..."

# Agregar/actualizar usuario en la base de datos tdbsam de Samba
# smbpasswd -a → agregar usuario (si no existe)
# smbpasswd -e → habilitar usuario
printf '%s\n%s\n' "${TM_PASSWORD}" "${TM_PASSWORD}" \
    | smbpasswd -a -s "${TM_USERNAME}" > /dev/null 2>&1

smbpasswd -e "${TM_USERNAME}" > /dev/null 2>&1

log "Contraseña Samba configurada para '${TM_USERNAME}'."

# ==============================================================================
# 7. Verificar y preparar directorio de backup
# ==============================================================================
step "Preparando directorio de backup /backup..."

if [ ! -d /backup ]; then
    error "El directorio /backup no existe. ¿Está el disco externo montado?"
    error "Verifica que TM_BACKUP_PATH en .env apunte al directorio correcto."
    exit 1
fi

# Verificar que el directorio tenga espacio disponible
AVAIL_KB=$(df -k /backup | awk 'NR==2 {print $4}')
if [ "${AVAIL_KB:-0}" -lt 1048576 ]; then
    warn "Menos de 1 GB disponible en /backup (${AVAIL_KB} KB). ¿Disco lleno?"
fi

# Ajustar propietario y permisos
chown -R "${TM_USERNAME}":"${TM_USERNAME}" /backup
chmod 750 /backup

log "Permisos de /backup configurados (propietario: ${TM_USERNAME})."

# Mostrar información del volumen
df -h /backup | awk 'NR==1 || /backup/{print}' | while read -r line; do
    log "Disco: $line"
done

# ==============================================================================
# 8. Validar configuración de Samba con testparm
# ==============================================================================
step "Validando smb.conf con testparm..."

if ! testparm -s /etc/samba/smb.conf > /dev/null 2>&1; then
    error "La configuración de smb.conf tiene errores:"
    testparm -s /etc/samba/smb.conf 2>&1 | while read -r line; do
        error "  $line"
    done
    exit 1
fi

log "smb.conf es válido."

# ==============================================================================
# 9. Iniciar Avahi (mDNS/Bonjour) si está habilitado
# ==============================================================================
if [ "${AVAHI_ENABLED}" = "true" ]; then
    step "Iniciando Avahi para auto-descubrimiento mDNS..."

    # D-Bus es requerido por avahi-daemon
    mkdir -p /var/run/dbus
    if ! dbus-daemon --system --fork 2>/dev/null; then
        warn "D-Bus no pudo iniciarse (puede que ya esté corriendo)."
    fi

    # Pequeña espera para que D-Bus arranque
    sleep 1

    # Iniciar avahi-daemon en background
    # --no-chroot: necesario en contenedores Docker
    if avahi-daemon --no-chroot -D 2>/dev/null; then
        log "Avahi iniciado. El servidor es auto-descubrible por macOS vía mDNS."
    else
        warn "Avahi no pudo iniciarse."
        warn "Las Macs deberán conectarse manualmente por IP."
        warn "Consejo: asegúrate de usar network_mode: host en docker-compose.yml"
    fi
else
    log "Avahi deshabilitado. Conecta el servidor manualmente por IP desde macOS."
fi

# ==============================================================================
# 10. Iniciar nmbd (NetBIOS name service)
# ==============================================================================
step "Iniciando nmbd (NetBIOS Name Service)..."

nmbd --foreground --no-process-group &
NMBD_PID=$!
log "nmbd iniciado (PID: ${NMBD_PID})."

# ==============================================================================
# 11. Mostrar resumen y arrancar smbd
# ==============================================================================
echo ""
header "======================================================"
header "   Time Machine Server – LISTO"
header "======================================================"
log "Share SMB   : \\\\$(hostname)\\${TM_SHARE_NAME}"
log "Usuario     : ${TM_USERNAME}"
log "Límite      : ${TM_VOLUME_SIZE_LIMIT} GB (0 = sin límite)"
log "mDNS/Avahi  : ${AVAHI_ENABLED}"
echo ""
log "Desde macOS:"
log "  1. Sistema → Time Machine → Seleccionar disco de respaldo"
log "  2. O conectar manualmente: smb://$(hostname)/${TM_SHARE_NAME}"
header "======================================================"
echo ""

# ==============================================================================
# Manejador de señales para apagado limpio
# ==============================================================================
cleanup() {
    echo ""
    step "Apagando servicios..."
    # Apagar smbd limpiamente si existe
    if [ -n "${SMBD_PID:-}" ]; then
        kill "${SMBD_PID}" 2>/dev/null || true
        wait "${SMBD_PID}" 2>/dev/null || true
    fi
    # Apagar nmbd
    kill "${NMBD_PID}" 2>/dev/null || true
    wait "${NMBD_PID}" 2>/dev/null || true
    # Apagar Avahi
    avahi-daemon --kill 2>/dev/null || true
    log "Apagado completo."
    exit 0
}

trap cleanup SIGTERM SIGINT SIGHUP

# ==============================================================================
# 12. Iniciar smbd en foreground (proceso principal)
# ==============================================================================
step "Iniciando smbd (proceso principal)..."

smbd --foreground --no-process-group &
SMBD_PID=$!
log "smbd iniciado (PID: ${SMBD_PID})."

# Esperar a que alguno de los procesos termine
# Si smbd cae, el contenedor se reiniciará (restart: unless-stopped)
wait "${SMBD_PID}"
