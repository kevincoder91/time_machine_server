# Time Machine Server en Docker – Raspberry Pi

Servidor Apple Time Machine completo basado en Samba (SMB), desplegado en Docker sobre Raspberry Pi OS (Debian). Permite que cualquier Mac de tu red realice backups automáticos en un disco duro externo conectado a la Raspberry Pi.

---

## Tabla de contenidos

1. [¿Por qué SMB en lugar de AFP?](#1-por-qué-smb-en-lugar-de-afp)
2. [Arquitectura de la solución](#2-arquitectura-de-la-solución)
3. [Requisitos previos](#3-requisitos-previos)
4. [Instalar Docker en Raspberry Pi](#4-instalar-docker-en-raspberry-pi)
5. [Identificar el disco externo](#5-identificar-el-disco-externo)
6. [Formatear el disco externo](#6-formatear-el-disco-externo)
7. [Montar el disco automáticamente (fstab)](#7-montar-el-disco-automáticamente-fstab)
8. [Configurar el servidor](#8-configurar-el-servidor)
9. [Construir y levantar el contenedor](#9-construir-y-levantar-el-contenedor)
10. [Conectarse desde macOS](#10-conectarse-desde-macos)
11. [Configurar Time Machine paso a paso](#11-configurar-time-machine-paso-a-paso)
12. [Verificar que el backup funciona](#12-verificar-que-el-backup-funciona)
13. [Firewall (opcional pero recomendado)](#13-firewall-opcional-pero-recomendado)
14. [Mantenimiento](#14-mantenimiento)
15. [Troubleshooting](#15-troubleshooting)

---

## 1. ¿Por qué SMB en lugar de AFP?

| Aspecto | AFP (Apple Filing Protocol) | SMB (Server Message Block) |
|---|---|---|
| Estado | **Obsoleto desde macOS 11 (Big Sur)** | **Estándar actual y soportado** |
| Soporte Time Machine | Eliminado en macOS 11+ | Completo desde macOS 10.9+ |
| Protocolo | Propietario de Apple | Abierto (Microsoft/Samba) |
| Seguridad | Cifrado limitado | SMB 3.0+ con cifrado AES |
| Performance | Inferior en redes modernas | Superior (SMB3 multicanal) |
| Mantenimiento | Sin actualizaciones activas | Mantenido activamente |

**Conclusión:** AFP fue descontinuado por Apple. Si tu Mac corre macOS 11 o superior, AFP simplemente **no funciona** para Time Machine. SMB con el módulo `fruit` de Samba es el reemplazo oficial y completo.

---

## 2. Arquitectura de la solución

```
┌─────────────────────────────────────────────────────────────┐
│                        Red Local (LAN)                      │
│                                                             │
│   ┌──────────────┐    SMB/445     ┌─────────────────────┐  │
│   │   MacBook    │ ─────────────► │   Raspberry Pi      │  │
│   │  Time Machine│ ◄───────────── │                     │  │
│   └──────────────┘   mDNS/5353   │  ┌───────────────┐  │  │
│                                  │  │ Docker        │  │  │
│   ┌──────────────┐               │  │ Container     │  │  │
│   │   iMac       │ ─────────────►│  │               │  │  │
│   │  Time Machine│               │  │  smbd (Samba) │  │  │
│   └──────────────┘               │  │  nmbd         │  │  │
│                                  │  │  avahi-daemon │  │  │
│                                  │  └──────┬────────┘  │  │
│                                  │         │ /backup    │  │
│                                  │  ┌──────▼────────┐  │  │
│                                  │  │ Disco externo │  │  │
│                                  │  │  /mnt/timem.  │  │  │
│                                  │  │  (ext4)       │  │  │
│                                  │  └───────────────┘  │  │
│                                  └─────────────────────┘  │
└─────────────────────────────────────────────────────────────┘
```

**Módulos VFS de Samba activos:**
- `catia` → traduce caracteres especiales de macOS (`:`, `?`, `*`, etc.)
- `fruit` → extensiones AAPL para SMB2+: Time Machine, resource forks, metadatos
- `streams_xattr` → almacena NTFS streams como atributos extendidos en ext4

---

## 3. Requisitos previos

### Hardware
- Raspberry Pi 3B+ / 4 / 4B / 5 (recomendado: RPi 4 con 2 GB+ RAM)
- Disco duro externo USB (HDD o SSD, mínimo 500 GB)
- Cable USB 3.0 para mejor rendimiento
- Raspberry Pi OS 64-bit (Bookworm recomendado)

### Software en la Raspberry Pi
- Raspberry Pi OS Lite o con escritorio (Debian Bookworm)
- Docker Engine 24+
- Docker Compose v2 (incluido con Docker Engine)

### Red
- Raspberry Pi y Macs en la **misma red local** (mismo router/switch)
- IP estática o reserva DHCP para la Raspberry Pi (recomendado)

### macOS
- macOS 10.9 Mavericks o superior (Time Machine con SMB)
- macOS 11 Big Sur o superior para compatibilidad total sin AFP

---

## 4. Instalar Docker en Raspberry Pi

Conecta por SSH a tu Raspberry Pi y ejecuta:

```bash
# Actualizar el sistema
sudo apt-get update && sudo apt-get upgrade -y

# Instalar dependencias necesarias para Docker
sudo apt-get install -y \
    ca-certificates \
    curl \
    gnupg \
    lsb-release

# Agregar la clave GPG oficial de Docker
sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/debian/gpg \
    | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
sudo chmod a+r /etc/apt/keyrings/docker.gpg

# Agregar el repositorio de Docker
echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
  https://download.docker.com/linux/debian \
  $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

# Instalar Docker Engine y Docker Compose
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin

# Agregar tu usuario al grupo docker (evita usar sudo con docker)
sudo usermod -aG docker $USER

# Aplicar el cambio de grupo (o cierra sesión y vuelve a entrar)
newgrp docker

# Verificar instalación
docker --version
docker compose version
```

**Salida esperada:**
```
Docker version 26.x.x, build xxxxxxx
Docker Compose version v2.x.x
```

---

## 5. Identificar el disco externo

Conecta el disco externo a la Raspberry Pi y ejecuta:

```bash
# Listar todos los discos y particiones
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,LABEL

# Ver detalles con UUID (necesario para fstab)
sudo blkid

# Ver logs del kernel para identificar el disco recién conectado
dmesg | tail -20
```

**Ejemplo de salida de `lsblk`:**
```
NAME        SIZE TYPE FSTYPE MOUNTPOINT  LABEL
sda         2.0T disk
└─sda1      2.0T part ext4              TimeMachine
mmcblk0    32.0G disk
├─mmcblk0p1  256M part vfat  /boot/firmware
└─mmcblk0p2 31.7G part ext4  /
```

En este ejemplo, el disco externo es `/dev/sda` y su partición es `/dev/sda1`.

> **Nota:** El nombre `sda`, `sdb`, etc. puede cambiar entre reinicios si tienes múltiples discos. Por eso usaremos el **UUID** en fstab (paso 7).

```bash
# Obtener el UUID específico del disco
sudo blkid /dev/sda1
# Salida ejemplo:
# /dev/sda1: UUID="a1b2c3d4-e5f6-7890-abcd-ef1234567890" TYPE="ext4" LABEL="TimeMachine"
```

---

## 6. Formatear el disco externo

> **ADVERTENCIA:** Este proceso **borrará todos los datos** del disco. Asegúrate de haber identificado correctamente el dispositivo en el paso anterior.

```bash
# Desmontar el disco si está montado automáticamente
sudo umount /dev/sda1 2>/dev/null || true

# (Opcional) Si el disco tiene particiones antiguas, reparticionarlo:
# sudo fdisk /dev/sda
# → Comando: o  (nueva tabla de particiones DOS vacía)
# → Comando: n  (nueva partición primaria)
# → Comando: p  (primaria)
# → Número: 1
# → Aceptar defaults para usar todo el disco
# → Comando: w  (escribir y salir)

# Formatear como ext4
# -L  → etiqueta del volumen
# -m 0 → reservar 0% para root (en discos de backup no es necesario)
sudo mkfs.ext4 -L "TimeMachine" -m 0 /dev/sda1

# Verificar el formateo
sudo e2label /dev/sda1
# Salida: TimeMachine
```

### ¿Por qué ext4?

| Sistema de archivos | Time Machine | Rendimiento | Soporte Linux | Cuotas |
|---|---|---|---|---|
| **ext4** | Excelente (vía Samba) | Alto | Nativo | Sí |
| exFAT | No recomendado | Medio | Kernel 5.4+ | No |
| NTFS | No recomendado | Bajo (ntfs-3g) | Emulación | No |
| btrfs | Posible | Variable | Nativo | Sí |

**ext4 es la elección correcta:** soporte nativo en Linux, atributos extendidos (xattr) necesarios para el módulo `fruit` de Samba, cuotas opcionales, y excelente estabilidad.

```bash
# Habilitar atributos extendidos en el volumen (necesario para fruit/xattr)
sudo tune2fs -o user_xattr /dev/sda1

# Verificar que el volumen está sano
sudo e2fsck -f /dev/sda1
```

---

## 7. Montar el disco automáticamente (fstab)

```bash
# Obtener el UUID del disco (guárdalo, lo necesitas a continuación)
UUID=$(sudo blkid -s UUID -o value /dev/sda1)
echo "UUID del disco: $UUID"

# Crear el punto de montaje
sudo mkdir -p /mnt/timemachine

# Agregar entrada al fstab para montaje automático en cada arranque
echo "UUID=${UUID}  /mnt/timemachine  ext4  defaults,noatime,nofail  0  2" \
    | sudo tee -a /etc/fstab
```

**Explicación de las opciones de fstab:**

| Opción | Descripción |
|---|---|
| `defaults` | rw, suid, dev, exec, auto, nouser, async |
| `noatime` | No actualiza tiempo de acceso → mejora rendimiento hasta 30% |
| `nofail` | Si el disco no está, el sistema arranca igualmente (importante para RPi) |
| `0` | No hacer dump del filesystem |
| `2` | Verificar filesystem al arrancar (después de root) |

```bash
# Montar ahora sin reiniciar
sudo mount -a

# Verificar que está montado correctamente
df -h /mnt/timemachine

# Ajustar permisos del punto de montaje
# (el contenedor ajustará los permisos internos al arrancar)
sudo chmod 777 /mnt/timemachine

# Verificar montaje persiste
cat /proc/mounts | grep timemachine
```

---

## 8. Configurar el servidor

```bash
# Clonar o copiar el proyecto a la Raspberry Pi
# Opción A: desde un pendrive o scp
# scp -r ./time_machine_server pi@192.168.1.100:~/

# Opción B: si usas git
# git clone <url-del-repo> ~/time_machine_server

# Entrar al directorio del proyecto
cd ~/time_machine_server

# Crear el archivo de configuración desde el ejemplo
cp .env.example .env

# Editar la configuración
nano .env
```

**Variables clave en `.env`:**

```bash
# IMPORTANTE: Cambia estas valores
TM_USERNAME=timemachine           # Usuario para autenticarse desde macOS
TM_PASSWORD=MiContraseñaSegura99  # Contraseña (mín. 8 caracteres)
TM_SHARE_NAME=TimeMachine         # Nombre del share (sin espacios)
TM_SERVER_NAME=RPi-TimeMachine    # Nombre en la red (máx. 15 chars)
TM_BACKUP_PATH=/mnt/timemachine   # Ruta del disco externo en la RPi
TM_VOLUME_SIZE_LIMIT=0            # 0=sin límite, o número en GB (ej: 500)
AVAHI_ENABLED=true                # true=auto-descubrimiento en macOS
```

---

## 9. Construir y levantar el contenedor

```bash
# Verificar que el disco esté montado
df -h /mnt/timemachine

# Construir la imagen Docker (primera vez, tarda ~3-5 minutos en RPi)
docker compose build

# Levantar el contenedor en background
docker compose up -d

# Ver los logs en tiempo real
docker compose logs -f

# Verificar que el contenedor está corriendo
docker compose ps
```

**Salida esperada de `docker compose ps`:**
```
NAME                  IMAGE                    COMMAND     SERVICE      STATUS    PORTS
timemachine-server    time_machine-timemachine  "..."      timemachine  running
```

**Salida esperada de `docker compose logs`:**
```
[=====] ======================================================
[=====]    Time Machine Server – Iniciando
[=====] ======================================================
[INFO ] Leyendo configuración desde variables de entorno...
[INFO ] Usuario      : timemachine
[INFO ] Share        : TimeMachine
[INFO ] Servidor     : RPi-TimeMachine
[INFO ] Avahi iniciado. El servidor es auto-descubrible por macOS vía mDNS.
[INFO ] nmbd iniciado (PID: 15).
[=====] ======================================================
[=====]    Time Machine Server – LISTO
[=====] ======================================================
[INFO ] Share SMB   : \\RPi-TimeMachine\TimeMachine
[INFO ] Usuario     : timemachine
```

### Comandos útiles de gestión

```bash
# Detener el contenedor
docker compose stop

# Reiniciar el contenedor
docker compose restart

# Ver logs con timestamp
docker compose logs --timestamps

# Acceder al shell del contenedor (para diagnóstico)
docker compose exec timemachine bash

# Actualizar la configuración (cambiar variables .env)
# 1. Editar .env
nano .env
# 2. Reiniciar el contenedor
docker compose down && docker compose up -d

# Ver uso de recursos
docker stats timemachine-server
```

---

## 10. Conectarse desde macOS

### Opción A: Conexión automática (si Avahi está habilitado)

En tu Mac, abre **Finder** y busca en la barra lateral bajo "Ubicaciones" o "Red". El servidor debería aparecer como `RPi-TimeMachine` (o el nombre que configuraste).

Si no aparece automáticamente:
1. Finder → `Cmd+K` (Conectar al servidor)
2. Escribe: `smb://RPi-TimeMachine` o `smb://RPi-TimeMachine/TimeMachine`
3. Clic en Conectar

### Opción B: Conexión manual por IP

```
1. Finder → Ir → Conectar al servidor (⌘K)
2. Escribe: smb://192.168.1.100/TimeMachine
   (reemplaza 192.168.1.100 con la IP real de tu Raspberry Pi)
3. Clic en Conectar
4. Selecciona "Usuario registrado"
5. Usuario: timemachine
6. Contraseña: (la que configuraste en .env)
```

### Verificar la conexión SMB desde Terminal (macOS)

```bash
# Verificar que el puerto SMB está accesible
# (instala nmap si no lo tienes: brew install nmap)
nmap -p 445 192.168.1.100

# O con nc (netcat)
nc -zv 192.168.1.100 445
# Salida esperada: Connection to 192.168.1.100 port 445 [tcp/microsoft-ds] succeeded!

# Listar shares disponibles en el servidor
smbutil view //timemachine@192.168.1.100
# Ingresa la contraseña cuando se solicite
# Salida esperada:
# Share         Type     Comments
# ----------------------------------------
# TimeMachine   Disk     Apple Time Machine Backup
```

---

## 11. Configurar Time Machine paso a paso

### macOS Ventura / Sonoma / Sequoia (13+)

1. Abre **Configuración del Sistema** (antes Preferencias del Sistema)
2. Busca **Time Machine** en la barra lateral
3. Clic en **Agregar disco de respaldo...**
4. En la lista verás `TimeMachine` en `RPi-TimeMachine` (si Avahi funciona)
   - Si no aparece: clic en **Conectar a un servidor** → `smb://192.168.1.100`
5. Selecciona el share `TimeMachine`
6. Clic en **Configurar disco**
7. Ingresa las credenciales:
   - **Usuario:** timemachine
   - **Contraseña:** (la que configuraste)
8. Clic en **Finalizar**
9. Time Machine iniciará el primer backup automáticamente

### macOS Monterey / Big Sur / Catalina (11-12)

1. Menú Apple → **Preferencias del Sistema** → **Time Machine**
2. Clic en **Seleccionar disco de respaldo...**
3. Si aparece en la lista, selecciónalo directamente
4. Si no aparece: clic en **Montar disco en red...**
   - URL: `smb://192.168.1.100/TimeMachine`
   - Usuario: timemachine
   - Contraseña: (la que configuraste)
5. Clic en **Usar disco**
6. Confirma y Time Machine empezará

### Guardar contraseña en el Keychain (recomendado)

Al conectar, marca la opción **"Guardar contraseña en llavero"** para que macOS no pida las credenciales en cada backup.

---

## 12. Verificar que el backup funciona

### En macOS

```bash
# Ver estado de Time Machine desde Terminal
tmutil status

# Salida cuando está haciendo backup:
# {
#     BackupPhase = ThinningPostBackup;
#     ClientID = "com.apple.backupd";
#     DestinationID = "XXXX";
#     Running = 1;
#     ...
# }

# Ver todos los destinos de Time Machine configurados
tmutil destinationinfo

# Ver el historial de backups
tmutil listbackups

# Iniciar un backup manual inmediatamente
tmutil startbackup

# Ver el progreso de un backup en curso
tmutil status | grep -E 'BackupPhase|Percent|TimeRemaining'
```

### En la Raspberry Pi

```bash
# Ver conexiones activas al servidor Samba
docker compose exec timemachine smbstatus

# Salida esperada durante un backup:
# Samba version 4.x.x
# PID     Username     IP Address      ...
# ---------------------------------------------------
# 123     timemachine  192.168.1.50    ...
#
# Service         pid    Machine    ...
# ---------------------------------------------------
# TimeMachine     123    192.168.1.50 ...

# Monitorear transferencia en tiempo real
docker compose exec timemachine bash -c \
    "while true; do smbstatus -b 2>/dev/null; sleep 5; done"

# Ver uso del disco de backup
df -h /mnt/timemachine

# Ver los archivos del backup (el sparsebundle de Time Machine)
ls -lh /mnt/timemachine/
# Verás algo como: MacBook-Pro.sparsebundle/

# Ver logs del contenedor en tiempo real
docker compose logs -f --tail=50
```

### Verificar la firma del backup (integridad)

```bash
# En macOS, verificar el sparsebundle de Time Machine
tmutil verifychecksums /Volumes/TimeMachine/TuMac.sparsebundle
```

---

## 13. Firewall (opcional pero recomendado)

### En la Raspberry Pi con `ufw`

```bash
# Instalar ufw si no está instalado
sudo apt-get install -y ufw

# Política por defecto: denegar entrante, permitir saliente
sudo ufw default deny incoming
sudo ufw default allow outgoing

# Permitir SSH (¡importante para no perder el acceso!)
sudo ufw allow ssh

# Permitir puertos SMB solo desde tu red local
# Reemplaza 192.168.1.0/24 con tu rango de red real
sudo ufw allow from 192.168.1.0/24 to any port 139 proto tcp comment "SMB NetBIOS"
sudo ufw allow from 192.168.1.0/24 to any port 445 proto tcp comment "SMB directo"
sudo ufw allow from 192.168.1.0/24 to any port 137 proto udp comment "NetBIOS Name"
sudo ufw allow from 192.168.1.0/24 to any port 138 proto udp comment "NetBIOS Datagram"

# Permitir mDNS (Bonjour/Avahi) para auto-descubrimiento
sudo ufw allow from 192.168.1.0/24 to any port 5353 proto udp comment "mDNS Avahi"

# Habilitar el firewall
sudo ufw enable

# Verificar reglas activas
sudo ufw status verbose
```

### Encontrar tu rango de red

```bash
# Ver la IP de la Raspberry Pi y deducir el rango
ip addr show eth0 | grep 'inet '
# Ejemplo: inet 192.168.1.100/24 → rango: 192.168.1.0/24

ip addr show wlan0 | grep 'inet '
# Para conexión WiFi
```

---

## 14. Mantenimiento

### Verificar el estado del disco regularmente

```bash
# Uso del disco de backup
df -h /mnt/timemachine

# Estado de salud del filesystem ext4
sudo e2fsck -n /dev/sda1   # -n = solo lectura, no repara

# Información SMART del disco (necesita smartmontools)
sudo apt-get install -y smartmontools
sudo smartctl -a /dev/sda

# Temperatura del disco
sudo smartctl -A /dev/sda | grep -i temp
```

### Backups del propio servidor

```bash
# Ver configuración activa del contenedor
docker compose exec timemachine testparm -s

# Hacer backup de la configuración del proyecto
tar -czf ~/timemachine-config-$(date +%Y%m%d).tar.gz \
    ~/time_machine_server/.env \
    ~/time_machine_server/docker-compose.yml \
    ~/time_machine_server/config/
```

### Actualizar la imagen Docker

```bash
cd ~/time_machine_server

# Reconstruir con cambios
docker compose down
docker compose build --no-cache
docker compose up -d
docker compose logs -f
```

### Gestionar backups viejos desde macOS

```bash
# Eliminar backups antiguos manualmente (en la Mac)
# Time Machine lo hace automáticamente, pero puedes forzarlo:
tmutil delete /Volumes/TimeMachine/Backups.backupdb/TuMac/YYYY-MM-DD-HHMMSS
```

---

## 15. Troubleshooting

### El servidor no aparece en Time Machine de macOS

**Diagnóstico:**
```bash
# En la Raspberry Pi, verificar que Avahi está anunciando el servicio
docker compose exec timemachine avahi-browse -a

# Verificar desde macOS que el puerto SMB está accesible
nc -zv 192.168.1.100 445

# Verificar que el contenedor está usando network_mode: host
docker inspect timemachine-server | grep -A5 '"NetworkMode"'
# Debe mostrar: "NetworkMode": "host"
```

**Soluciones:**
1. Usar `AVAHI_ENABLED=false` y conectar por IP manualmente: `smb://192.168.1.100/TimeMachine`
2. Asegurarse de que el contenedor usa `network_mode: host`
3. Reiniciar el contenedor: `docker compose restart`
4. En macOS: Terminal → `sudo killall -HUP mDNSResponder` (reinicia mDNS)

---

### Error de autenticación desde macOS

**Síntoma:** "El nombre de usuario o contraseña son incorrectos"

```bash
# Verificar que el usuario Samba existe en el contenedor
docker compose exec timemachine pdbedit -L

# Verificar que la contraseña es correcta probando desde la RPi
docker compose exec timemachine bash -c \
    "smbclient -U timemachine //localhost/TimeMachine -c 'ls'"
```

**Soluciones:**
1. Actualizar la contraseña: cambiar `TM_PASSWORD` en `.env` y reiniciar el contenedor
2. En macOS, eliminar las credenciales guardadas: Utilidad de Contraseñas → buscar "RPi-TimeMachine" → eliminar
3. Verificar que no hay caracteres especiales problemáticos en la contraseña (`@`, `"`, `\`, `'`)

---

### El disco de backup no es visible o no monta

**Síntoma:** El share SMB conecta pero aparece vacío o con error de permiso

```bash
# Verificar que el disco está montado en la RPi
mount | grep timemachine
df -h /mnt/timemachine

# Verificar permisos del punto de montaje
ls -la /mnt/timemachine

# Verificar permisos dentro del contenedor
docker compose exec timemachine ls -la /backup

# Si el disco no está montado, montarlo manualmente
sudo mount /mnt/timemachine
# O: sudo mount -a  (monta todo lo de fstab)
```

**Soluciones:**
1. Si el disco no aparece: desconectar y reconectar el USB, luego `sudo mount -a`
2. Si hay errores de escritura: `docker compose exec timemachine chown -R timemachine:timemachine /backup`
3. Verificar que `/mnt/timemachine` en `.env` coincide con el punto de montaje real

---

### El backup falla con error "no se puede acceder al volumen de respaldo"

**Síntoma:** Time Machine inicia pero luego falla

```bash
# Ver logs detallados del servidor durante el backup
docker compose logs -f

# Verificar el sparsebundle en el disco
ls -la /mnt/timemachine/
# Debe haber un archivo: NombreMac.sparsebundle/

# Verificar integridad del sparsebundle (en macOS)
# hdiutil verify /Volumes/TimeMachine/TuMac.sparsebundle
```

**Soluciones:**
1. Verificar que los módulos VFS están cargados: `docker compose exec timemachine testparm -s | grep "vfs objects"`
2. Verificar atributos extendidos en el disco: `docker compose exec timemachine bash -c "setfattr -n user.test -v test /backup && getfattr -n user.test /backup && echo OK"`
3. Si el sparsebundle está corrupto, elimínalo y deja que Time Machine cree uno nuevo

---

### Alto consumo de CPU en Raspberry Pi durante backup

**Diagnóstico:**
```bash
# Ver uso de CPU del contenedor
docker stats timemachine-server

# Ver procesos dentro del contenedor
docker compose exec timemachine top
```

**Soluciones:**
1. Es normal durante el **primer backup** (puede tardar horas). Los backups incrementales son mucho más rápidos.
2. Si persiste, ajustar el límite de CPU en `docker-compose.yml`:
   ```yaml
   cpus: '0.5'  # Limitar al 50% de un core
   ```

---

### Error en los logs: "Failed to init server info for share"

```bash
# Verificar la configuración de smb.conf generada
docker compose exec timemachine cat /etc/samba/smb.conf

# Validar con testparm
docker compose exec timemachine testparm -s

# Verificar que los módulos VFS están disponibles
docker compose exec timemachine bash -c \
    "find /usr/lib -name 'catia.so' -o -name 'fruit.so' -o -name 'streams_xattr.so' 2>/dev/null"
```

---

### Reconstruir desde cero (reset total)

```bash
# ADVERTENCIA: Los backups existentes se conservan en el disco.
# Solo se reinicia el contenedor y su configuración.

cd ~/time_machine_server

# Detener y eliminar el contenedor y la imagen
docker compose down
docker rmi time_machine_server-timemachine 2>/dev/null || true

# Verificar configuración en .env
nano .env

# Reconstruir completamente
docker compose build --no-cache
docker compose up -d
docker compose logs -f
```

---

## Estructura del proyecto

```
time_machine_server/
├── Dockerfile                  # Imagen basada en debian:bookworm-slim
├── docker-compose.yml          # Orquestación del contenedor
├── .env.example                # Plantilla de configuración
├── .env                        # Tu configuración (crea desde .env.example)
├── config/
│   ├── smb.conf                # Plantilla de configuración Samba
│   └── avahi/
│       └── timemachine.service # Anuncio mDNS/Bonjour para macOS
├── scripts/
│   └── entrypoint.sh           # Script de inicialización del contenedor
└── README.md                   # Esta documentación
```

---

## Seguridad: resumen de buenas prácticas aplicadas

- **SMB2/3 obligatorio**: SMB1 rechazado (`server min protocol = SMB2`)
- **Autenticación por usuario**: no acceso anónimo ni guest
- **Acceso limitado**: solo el usuario configurado puede acceder al share (`valid users`)
- **Propiedad forzada**: todos los archivos son del usuario TM (`force user`)
- **Firewall**: reglas UFW para limitar acceso a la red local únicamente
- **Contraseña en `.env`**: nunca hardcodeada en la imagen Docker
- **Imagen slim**: superficie de ataque mínima (sin servicios innecesarios)
- **No ejecuta como root**: el proceso smbd no necesita privilegios root para el share
- **Logs rotativos**: evita llenar el disco de la SD card

---

*Probado en: Raspberry Pi 4 (4GB), Raspberry Pi OS Bookworm 64-bit, Docker 26.x, macOS Sonoma 14.x y Sequoia 15.x*
