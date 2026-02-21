# ==============================================================================
# Time Machine Server – Dockerfile
# ==============================================================================
# Propósito : Servidor SMB/Samba compatible con Apple Time Machine
# Base      : debian:bookworm-slim (mejor soporte de Samba que Alpine en ARM)
# Arq.      : Multi-arch – funciona en arm64 (RPi 4/5), armv7 (RPi 3) y amd64
# ==============================================================================

FROM debian:bookworm-slim

LABEL org.opencontainers.image.title="Time Machine Server"
LABEL org.opencontainers.image.description="Apple Time Machine via SMB/Samba – Optimized for Raspberry Pi (ARM)"
LABEL org.opencontainers.image.base.name="debian:bookworm-slim"

# Evita prompts interactivos durante la instalación de paquetes
ENV DEBIAN_FRONTEND=noninteractive

# ------------------------------------------------------------------------------
# Instalar dependencias
# ------------------------------------------------------------------------------
# samba              – servidor SMB con soporte fruit/Time Machine
# samba-vfs-modules  – módulos VFS: catia, fruit, streams_xattr (CRÍTICOS)
# attr / libattr1    – soporte de atributos extendidos (xattr), requerido por fruit
# avahi-daemon       – mDNS/Bonjour para auto-descubrimiento en macOS
# avahi-utils        – herramientas CLI de Avahi (avahi-browse, etc.)
# dbus               – bus de mensajes requerido por avahi-daemon
# procps             – ps, kill (útiles para diagnóstico)
# dumb-init          – init mínimo para manejo correcto de señales en Docker
# ------------------------------------------------------------------------------
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        samba \
        samba-vfs-modules \
        attr \
        libattr1 \
        avahi-daemon \
        avahi-utils \
        dbus \
        procps \
        dumb-init \
    && rm -rf /var/lib/apt/lists/* \
    && apt-get clean

# Crear directorio de backup con permisos abiertos inicialmente
# (el entrypoint los ajustará al usuario correcto)
RUN mkdir -p /backup && chmod 777 /backup

# Crear directorio para la base de datos de Samba
RUN mkdir -p /var/lib/samba/private

# ------------------------------------------------------------------------------
# Copiar archivos de configuración
# ------------------------------------------------------------------------------

# smb.conf se copia como plantilla; el entrypoint.sh la procesa con los
# valores de las variables de entorno antes de iniciar smbd
COPY config/smb.conf /etc/samba/smb.conf.template

# Servicio Avahi para anunciar el share de Time Machine por mDNS
COPY config/avahi/timemachine.service /etc/avahi/services/timemachine.service

# Script de inicialización
COPY scripts/entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

# ------------------------------------------------------------------------------
# Puertos expuestos
# ------------------------------------------------------------------------------
# 137/udp  – NetBIOS Name Service (nbns) – resolución de nombres
# 138/udp  – NetBIOS Datagram Service    – mensajes de broadcast
# 139/tcp  – NetBIOS Session Service     – SMB sobre NetBIOS (legado)
# 445/tcp  – SMB directo (Direct Hosted) – Time Machine moderno usa ESTE
EXPOSE 137/udp 138/udp 139/tcp 445/tcp

# Punto de montaje para el disco externo
VOLUME ["/backup"]

# dumb-init como PID 1 para reenvío correcto de señales a smbd/nmbd
ENTRYPOINT ["/usr/bin/dumb-init", "--", "/entrypoint.sh"]
