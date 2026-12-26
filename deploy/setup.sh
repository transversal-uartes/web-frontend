#!/usr/bin/env bash
# ==============================================================================
# Instalador y Configurador Interactivo - Frontend Dpto. Transversal (FrankenPHP)
# ==============================================================================
# Uso: sudo bash deploy/setup.sh
#
# Qué hace este script:
#   1. Instala dependencias base (curl, whiptail) y FrankenPHP si faltan.
#   2. Detecta automáticamente configuraciones previas (.env existente o
#      variables `env ...` en un Caddyfile antiguo) para migrarlas sin pérdida.
#   3. Muestra una interfaz de terminal (TUI) para configurar puerto (:8000),
#      URL del backend Bun (127.0.0.1:8100), ubicación segura de .env (fuera
#      de public/) y variables de entorno de los módulos PHP.
#   4. Valida el Caddyfile con `frankenphp validate` antes de tocar systemd.
#   5. Crea/actualiza la unidad systemd (frontend-php.service), reinicia y
#      ejecuta pruebas automáticas (HTTP 200 en /, 404 en /.git/config y 404
#      personalizado con alwaysdata.html).
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
PARENT_DIR="$(dirname "$REPO_DIR")"
CADDYFILE_PATH="$REPO_DIR/Caddyfile"
TUI_TITLE="Configurador Frontend - Dpto. Transversal (FrankenPHP)"
USE_TUI=1

# ------------------------------------------------------------------------------
# Re-ejecutar con sudo si no somos root
# ------------------------------------------------------------------------------
if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "Este script requiere permisos de administrador (sudo) para instalar paquetes y configurar systemd."
    exec sudo bash "$0" "$@"
fi

if [[ ! -f "$CADDYFILE_PATH" ]]; then
    echo "ERROR: No se encontró $CADDYFILE_PATH. Ejecuta este script desde el repositorio web-frontend."
    exit 1
fi

DEFAULT_USER="${SUDO_USER:-$(stat -c '%U' "$REPO_DIR" 2>/dev/null || echo mediacolab)}"
[[ "$DEFAULT_USER" == "root" ]] && DEFAULT_USER="mediacolab"

# ------------------------------------------------------------------------------
# Helpers de Interfaz (whiptail con respaldo CLI)
# ------------------------------------------------------------------------------
if [[ ! -t 0 || ! -t 1 ]]; then
    USE_TUI=0
fi

ensure_base_packages() {
    local missing=()
    for cmd_pkg in "curl:curl" "whiptail:whiptail"; do
        local cmd="${cmd_pkg%%:*}"
        local pkg="${cmd_pkg##*:}"
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$pkg")
        fi
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        echo "[*] Instalando paquetes base faltantes: ${missing[*]}..."
        apt-get update -qq
        apt-get install -y -qq "${missing[@]}"
    fi
    if ! command -v whiptail >/dev/null 2>&1; then
        USE_TUI=0
    fi
}

ui_msg() {
    local text="$1"
    if [[ "$USE_TUI" -eq 1 ]]; then
        whiptail --title "$TUI_TITLE" --msgbox "$text" 18 76
    else
        echo -e "\n============================================================\n$text\n============================================================\n"
    fi
}

ui_yesno() {
    local text="$1"
    local default_no="${2:-no}"
    if [[ "$USE_TUI" -eq 1 ]]; then
        if [[ "$default_no" == "yes" ]]; then
            whiptail --title "$TUI_TITLE" --defaultno --yesno "$text" 15 76
        else
            whiptail --title "$TUI_TITLE" --yesno "$text" 15 76
        fi
        return $?
    else
        local ans
        read -r -p "$text [s/N]: " ans
        [[ "$ans" =~ ^[sSyY]$ ]]
    fi
}

ui_input() {
    local prompt="$1"
    local default_val="${2:-}"
    local result=""
    if [[ "$USE_TUI" -eq 1 ]]; then
        result=$(whiptail --title "$TUI_TITLE" --inputbox "$prompt" 12 76 "$default_val" 3>&1 1>&2 2>&3) || {
            echo "Operación cancelada por el usuario." >&2
            exit 1
        }
    else
        read -r -p "$prompt [$default_val]: " result
        result="${result:-$default_val}"
    fi
    printf '%s' "$result"
}

ui_menu() {
    local prompt="$1"
    shift
    local result=""
    if [[ "$USE_TUI" -eq 1 ]]; then
        result=$(whiptail --title "$TUI_TITLE" --menu "$prompt" 16 76 6 "$@" 3>&1 1>&2 2>&3) || {
            echo "Operación cancelada por el usuario." >&2
            exit 1
        }
    else
        echo -e "\n$prompt" >&2
        local opts=("$@")
        local i=0
        while [[ $i -lt ${#opts[@]} ]]; do
            echo "  ${opts[$i]}) ${opts[$((i+1))]}" >&2
            i=$((i+2))
        done
        read -r -p "Elige una opción [${opts[0]}]: " result
        result="${result:-${opts[0]}}"
    fi
    printf '%s' "$result"
}

# Leer variable desde .env
read_env_var() {
    local file="$1"
    local key="$2"
    [[ -f "$file" ]] || return 0
    local line
    line=$(grep -E "^[[:space:]]*${key}=" "$file" | tail -n 1 || true)
    [[ -n "$line" ]] || return 0
    local val="${line#*=}"
    if [[ "$val" =~ ^\"(.*)\"$ ]]; then
        val="${BASH_REMATCH[1]}"
    elif [[ "$val" =~ ^\'(.*)\'$ ]]; then
        val="${BASH_REMATCH[1]}"
    fi
    printf '%s' "$val"
}

# Migrar variable `env KEY "VAL"` desde un Caddyfile antiguo (si existe)
read_legacy_caddy_env() {
    local file="$1"
    local key="$2"
    [[ -f "$file" ]] || return 0
    local line
    line=$(grep -E "^[[:space:]]*env[[:space:]]+${key}[[:space:]]+" "$file" | tail -n 1 || true)
    [[ -n "$line" ]] || return 0
    local val
    val=$(printf '%s' "$line" | sed -E "s/^[[:space:]]*env[[:space:]]+${key}[[:space:]]+//; s/[[:space:]]*$//")
    if [[ "$val" =~ ^\"(.*)\"$ ]]; then
        val="${BASH_REMATCH[1]}"
    elif [[ "$val" =~ ^\'(.*)\'$ ]]; then
        val="${BASH_REMATCH[1]}"
    fi
    printf '%s' "$val"
}

# Escapar valor para escribir entre comillas dobles en .env
env_escape() {
    local v="$1"
    v="${v//\\/\\\\}"
    v="${v//\"/\\\"}"
    printf '"%s"' "$v"
}

find_frankenphp() {
    if [[ -x /usr/local/bin/frankenphp ]]; then
        printf '/usr/local/bin/frankenphp'
        return 0
    fi
    command -v frankenphp 2>/dev/null || return 1
}

install_frankenphp() {
    echo "[*] Descargando e instalando FrankenPHP oficial en /usr/local/bin/frankenphp..."
    local tmpdir
    tmpdir="$(mktemp -d)"
    (cd "$tmpdir" && curl -fsSL https://frankenphp.dev/install.sh | sh)
    install -m 0755 "$tmpdir/frankenphp" /usr/local/bin/frankenphp
    rm -rf "$tmpdir"
}

# ------------------------------------------------------------------------------
# Inicio del flujo interactivo
# ------------------------------------------------------------------------------
ensure_base_packages

ui_msg "Bienvenido al instalador del Frontend PHP (FrankenPHP).\n\nRepositorio detectado:\n  $REPO_DIR\n\nEste asistente instalará FrankenPHP (si falta), configurará el archivo .env fuera de la raíz pública, validará el Caddyfile y configurará systemd."

# 1. Usuario y servicio
SERVICE_USER=$(ui_input "Usuario de Linux que ejecutará FrankenPHP:" "$DEFAULT_USER")
if ! id "$SERVICE_USER" >/dev/null 2>&1; then
    ui_msg "ERROR: El usuario '$SERVICE_USER' no existe en el sistema."
    exit 1
fi

SERVICE_NAME=$(ui_input "Nombre del servicio systemd (sin .service):" "frontend-php")
SERVICE_NAME="${SERVICE_NAME%.service}"
UNIT_PATH="/etc/systemd/system/${SERVICE_NAME}.service"

# 2. Verificar / instalar FrankenPHP
FRANKEN_BIN="$(find_frankenphp || true)"
if [[ -z "$FRANKEN_BIN" ]]; then
    if ui_yesno "No se encontró FrankenPHP instalado.\n\n¿Deseas descargar e instalar el binario oficial en /usr/local/bin/frankenphp?"; then
        install_frankenphp
        FRANKEN_BIN="/usr/local/bin/frankenphp"
    else
        ui_msg "FrankenPHP es obligatorio para servir el frontend. Abortando."
        exit 1
    fi
fi

# 3. Ubicación del archivo .env (por defecto en la carpeta padre, fuera de public/)
DEFAULT_ENV_PATH="$PARENT_DIR/.env"
if [[ "$PARENT_DIR" == "/" || "$PARENT_DIR" == "/opt" || "$PARENT_DIR" == "/var/www" || "$PARENT_DIR" == "/home" ]]; then
    DEFAULT_ENV_PATH="$REPO_DIR/.env"
fi
ENV_FILE=$(ui_input "Ruta del archivo .env (recomendado fuera de public/):" "$DEFAULT_ENV_PATH")

# Detectar Caddyfile antiguo fuera del repo (ej. /opt/servidor/frontend/Caddyfile)
LEGACY_CADDYFILE=""
if [[ -f "$PARENT_DIR/Caddyfile" && "$PARENT_DIR/Caddyfile" != "$CADDYFILE_PATH" ]]; then
    LEGACY_CADDYFILE="$PARENT_DIR/Caddyfile"
fi

# Helper: obtiene valor actual desde .env, o si no existe, desde Caddyfile antiguo
get_current() {
    local key="$1"
    local fallback="${2:-}"
    local val=""
    val="$(read_env_var "$ENV_FILE" "$key")"
    if [[ -z "$val" && -n "$LEGACY_CADDYFILE" ]]; then
        val="$(read_legacy_caddy_env "$LEGACY_CADDYFILE" "$key")"
    fi
    printf '%s' "${val:-$fallback}"
}

# 4. Puerto, Backend URL y servicio backend
CUR_SERVER_NAME="$(get_current "SERVER_NAME" ":8000")"
CUR_BACKEND_URL="$(get_current "BACKEND_URL" "127.0.0.1:8100")"

PORT_RAW=$(ui_input "Puerto o dirección de escucha para FrankenPHP (ej. :8000 o 8000):" "$CUR_SERVER_NAME")
if [[ "$PORT_RAW" =~ ^[0-9]+$ ]]; then
    SERVER_NAME=":${PORT_RAW}"
else
    SERVER_NAME="$PORT_RAW"
fi

BACKEND_URL=$(ui_input "Dirección interna del Backend Bun.js para /api/* (host:puerto):" "$CUR_BACKEND_URL")
BACKEND_SERVICE=$(ui_input "Nombre del servicio systemd del backend (para orden de arranque):" "backend-bun.service")

# 5. Cargar/migrar variables PHP del frontend
CUR_ADMIN_SECRET="$(get_current "ADMIN_SECRET" "")"
CUR_PRONOMBRE="$(get_current "PRONOMBRE_TECNICO" "Estimado")"
CUR_NOMBRE="$(get_current "NOMBRE_TECNICO" "José A. Medina")"
CUR_CORREO="$(get_current "CORREO_TECNICO" "jose.medina@uartes.edu.ec")"
CUR_CC="$(get_current "CORREOS_CC" "direccion.transver@uartes.edu.ec")"
CUR_AUTOR="$(get_current "AUTOR_SISTEMA" "JoeX92 & Gemini Pro")"
CUR_GITHUB="$(get_current "GITHUB_URL" "https://github.com/JoeX92")"
CUR_INV_CSV="$(get_current "INVENTARIO_CSV_URL" "")"
if [[ -z "$CUR_INV_CSV" ]]; then
    CUR_INV_CSV="$(get_current "CSV_URL" "")"
fi
CUR_GAPI_KEY="$(get_current "GOOGLE_API_KEY" "")"

EDIT_VARS="edit"
if [[ -f "$ENV_FILE" && -n "$CUR_ADMIN_SECRET" ]]; then
    EDIT_VARS=$(ui_menu "Se detectó un archivo .env existente en $ENV_FILE." \
        "keep" "Mantener variables PHP actuales (solo actualizar puerto/backend)" \
        "edit" "Revisar y editar todas las variables del frontend")
elif [[ -n "$LEGACY_CADDYFILE" && -n "$CUR_ADMIN_SECRET" ]]; then
    EDIT_VARS=$(ui_menu "Se detectaron variables en $LEGACY_CADDYFILE.\nSe pueden migrar automáticamente a $ENV_FILE." \
        "keep" "Migrar todas las variables detectadas automáticamente (Recomendado)" \
        "edit" "Revisar y editar cada variable una por una antes de guardar")
fi

ADMIN_SECRET="$CUR_ADMIN_SECRET"
PRONOMBRE_TECNICO="$CUR_PRONOMBRE"
NOMBRE_TECNICO="$CUR_NOMBRE"
CORREO_TECNICO="$CUR_CORREO"
CORREOS_CC="$CUR_CC"
AUTOR_SISTEMA="$CUR_AUTOR"
GITHUB_URL="$CUR_GITHUB"
INVENTARIO_CSV_URL="$CUR_INV_CSV"
GOOGLE_API_KEY="$CUR_GAPI_KEY"

if [[ "$EDIT_VARS" == "edit" ]]; then
    ADMIN_SECRET=$(ui_input "ADMIN_SECRET (clave para modo kiosco oficial ?kiosk=...):" "$CUR_ADMIN_SECRET")
    PRONOMBRE_TECNICO=$(ui_input "PRONOMBRE_TECNICO (Estimado / Estimada / Estimade):" "$CUR_PRONOMBRE")
    NOMBRE_TECNICO=$(ui_input "NOMBRE_TECNICO:" "$CUR_NOMBRE")
    CORREO_TECNICO=$(ui_input "CORREO_TECNICO:" "$CUR_CORREO")
    CORREOS_CC=$(ui_input "CORREOS_CC (separados por coma):" "$CUR_CC")
    AUTOR_SISTEMA=$(ui_input "AUTOR_SISTEMA (créditos en pie de página):" "$CUR_AUTOR")
    GITHUB_URL=$(ui_input "GITHUB_URL:" "$CUR_GITHUB")
    INVENTARIO_CSV_URL=$(ui_input "INVENTARIO_CSV_URL (URL del Google Sheet CSV publicado):" "$CUR_INV_CSV")
    GOOGLE_API_KEY=$(ui_input "GOOGLE_API_KEY (para Google Calendar en /reservas):" "$CUR_GAPI_KEY")
fi

# 6. Confirmación resumen
SUMMARY="Resumen de configuración a aplicar:\n\n"
SUMMARY+="  Repositorio (webroot): $REPO_DIR\n"
SUMMARY+="  Caddyfile versionado:  $CADDYFILE_PATH\n"
SUMMARY+="  Binario FrankenPHP:    $FRANKEN_BIN\n"
SUMMARY+="  Usuario servicio:      $SERVICE_USER\n"
SUMMARY+="  Unidad systemd:        $UNIT_PATH\n"
SUMMARY+="  Escucha en:            ${SERVER_NAME}\n"
SUMMARY+="  Proxy /api/* hacia:    ${BACKEND_URL}\n"
SUMMARY+="  Archivo .env:          ${ENV_FILE} (permisos 600)\n"
if [[ -n "$LEGACY_CADDYFILE" ]]; then
    SUMMARY+="  Respaldo antiguo:      Se respaldará ${LEGACY_CADDYFILE}\n"
fi
SUMMARY+="\n¿Deseas validar y aplicar esta configuración ahora?"

if ! ui_yesno "$SUMMARY"; then
    echo "Instalación cancelada."
    exit 0
fi

# ------------------------------------------------------------------------------
# Aplicación de cambios
# ------------------------------------------------------------------------------
mkdir -p "$(dirname "$ENV_FILE")"
if [[ -f "$ENV_FILE" ]]; then
    cp -a "$ENV_FILE" "${ENV_FILE}.bak.$(date +%Y%m%d_%H%M%S)"
fi

echo "[*] Escribiendo $ENV_FILE..."
{
    echo "# Generado por deploy/setup.sh el $(date -Is)"
    echo "SERVER_NAME=$(env_escape "$SERVER_NAME")"
    echo "SITE_ROOT=$(env_escape "$REPO_DIR")"
    echo "BACKEND_URL=$(env_escape "$BACKEND_URL")"
    echo ""
    echo "ADMIN_SECRET=$(env_escape "$ADMIN_SECRET")"
    echo "PRONOMBRE_TECNICO=$(env_escape "$PRONOMBRE_TECNICO")"
    echo "NOMBRE_TECNICO=$(env_escape "$NOMBRE_TECNICO")"
    echo "CORREO_TECNICO=$(env_escape "$CORREO_TECNICO")"
    echo "CORREOS_CC=$(env_escape "$CORREOS_CC")"
    echo "AUTOR_SISTEMA=$(env_escape "$AUTOR_SISTEMA")"
    echo "GITHUB_URL=$(env_escape "$GITHUB_URL")"
    echo "INVENTARIO_CSV_URL=$(env_escape "$INVENTARIO_CSV_URL")"
    # Se exporta también CSV_URL para compatibilidad mientras catalogo/index.php use CSV_URL
    echo "CSV_URL=$(env_escape "$INVENTARIO_CSV_URL")"
    echo "GOOGLE_API_KEY=$(env_escape "$GOOGLE_API_KEY")"
} > "$ENV_FILE"

chown "${SERVICE_USER}:${SERVICE_USER}" "$ENV_FILE"
chmod 600 "$ENV_FILE"

# Validar Caddyfile antes de modificar systemd (sin evaluar secretos del .env en bash)
echo "[*] Validando sintaxis de $CADDYFILE_PATH con FrankenPHP..."
if ! SERVER_NAME="$SERVER_NAME" SITE_ROOT="$REPO_DIR" BACKEND_URL="$BACKEND_URL" \
    "$FRANKEN_BIN" validate --config "$CADDYFILE_PATH"; then
    ui_msg "❌ ERROR: La validación del Caddyfile falló. No se modificó el servicio systemd.\nRevisa $CADDYFILE_PATH y vuelve a intentar."
    exit 1
fi

# Respaldar Caddyfile antiguo en carpeta padre para evitar confusión
if [[ -n "$LEGACY_CADDYFILE" && -f "$LEGACY_CADDYFILE" ]]; then
    BACKUP_CADDY="${LEGACY_CADDYFILE}.bak.$(date +%Y%m%d_%H%M%S)"
    echo "[*] Respaldando Caddyfile anterior en $BACKUP_CADDY..."
    mv "$LEGACY_CADDYFILE" "$BACKUP_CADDY"
    chmod 600 "$BACKUP_CADDY"
fi

echo "[*] Creando unidad systemd en $UNIT_PATH..."
cat <<EOF > "$UNIT_PATH"
[Unit]
Description=Frontend FrankenPHP Server - Dpto. Transversal UArtes
After=network-online.target ${BACKEND_SERVICE}
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${PARENT_DIR}
EnvironmentFile=${ENV_FILE}
Environment=SITE_ROOT=${REPO_DIR}
Environment=TZ=America/Guayaquil
ExecStart=${FRANKEN_BIN} run --config ${CADDYFILE_PATH}
ExecReload=${FRANKEN_BIN} reload --config ${CADDYFILE_PATH}
Restart=always
RestartSec=3
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

# Extraer número de puerto si SERVER_NAME es :PUERTO o host:PUERTO
LISTEN_PORT=""
if [[ "$SERVER_NAME" =~ :([0-9]+)$ ]]; then
    LISTEN_PORT="${BASH_REMATCH[1]}"
fi

# Firewall UFW opcional si está activo
if [[ -n "$LISTEN_PORT" ]] && command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    if ui_yesno "UFW está activo.\n\n¿Deseas abrir el puerto ${LISTEN_PORT}/tcp en UFW?" "no"; then
        ufw allow "${LISTEN_PORT}/tcp" comment "Transversal Frontend FrankenPHP"
    fi
fi

echo "[*] Recargando systemd y reiniciando ${SERVICE_NAME}.service..."
systemctl daemon-reload
systemctl enable "${SERVICE_NAME}.service"
systemctl restart "${SERVICE_NAME}.service"

sleep 2

STATUS_ACTIVE="$(systemctl is-active "${SERVICE_NAME}.service" || true)"

# Pruebas automáticas de verificación local
SMOKE_REPORT=""
if [[ "$STATUS_ACTIVE" == "active" && -n "$LISTEN_PORT" ]]; then
    CODE_ROOT=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${LISTEN_PORT}/" || echo "ERR")
    CODE_GIT=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${LISTEN_PORT}/.git/config" || echo "ERR")
    BODY_404=$(curl -s -w '\n%{http_code}' "http://127.0.0.1:${LISTEN_PORT}/ruta-inexistente-check" || echo "ERR")
    CODE_404="$(echo "$BODY_404" | tail -n 1)"
    HAS_ALWAYSDATA="no"
    echo "$BODY_404" | grep -qi "alwaysdata" && HAS_ALWAYSDATA="sí"

    SMOKE_REPORT="\nPruebas automáticas (localhost:${LISTEN_PORT}):\n"
    SMOKE_REPORT+="  • GET /              -> HTTP ${CODE_ROOT} (esperado: 200)\n"
    SMOKE_REPORT+="  • GET /.git/config   -> HTTP ${CODE_GIT} (esperado: 404 bloqueado)\n"
    SMOKE_REPORT+="  • GET /inexistente   -> HTTP ${CODE_404} · alwaysdata.html: ${HAS_ALWAYSDATA}\n"
fi

if [[ "$STATUS_ACTIVE" == "active" ]]; then
    ui_msg "✅ Frontend FrankenPHP configurado y activo.\n\nServicio: ${SERVICE_NAME}.service (${STATUS_ACTIVE})\nEscucha:  ${SERVER_NAME}\nProxy API: /api/* -> ${BACKEND_URL}\nEnv file: ${ENV_FILE}${SMOKE_REPORT}\nComandos útiles:\n  sudo systemctl reload ${SERVICE_NAME}.service\n  journalctl -u ${SERVICE_NAME}.service -f"
else
    LOGS="$(journalctl -u "${SERVICE_NAME}.service" -n 15 --no-pager 2>/dev/null || true)"
    ui_msg "⚠️ El servicio ${SERVICE_NAME}.service no quedó activo (estado: ${STATUS_ACTIVE}).\n\nÚltimos logs:\n${LOGS}"
    exit 1
fi
