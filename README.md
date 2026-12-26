# Web Frontend — Dpto. Transversal (UArtes)

Plataforma web modular en PHP (servida con **FrankenPHP**) para los laboratorios **Recinto Lab** y **Mediaco Lab** del Departamento Transversal de la Universidad de las Artes.

## Módulos incluidos

| Ruta | Archivo | Descripción |
|---|---|---|
| `/` | `index.php` | Portal principal con accesos a los servicios, tema claro/oscuro y redes sociales. |
| `/reservas` | `reservas/index.php` | Calendario interactivo (FullCalendar v6 + Google Calendar API v3) y generador de solicitud por correo. |
| `/catalogo` | `catalogo/index.php` | Catálogo de equipos desde Google Sheets (CSV), miniaturas en `catalogo/img/` y solicitud de préstamo. |
| `/registros` | `registros/index.php` | Kiosco de control de acceso (QR/cédula), modo eventos (`?evento=...`) y gestión de préstamos vía `/api/kiosk`. |
| `/actas` | `actas/index.php` | Generador de actas con TinyMCE 6, plantillas dinámicas y formatos de tablas vía `/api/actas`. |

## Requisitos

- **FrankenPHP** (`/usr/local/bin/frankenphp`, v1.13+ / PHP 8.5 / Caddy v2.11 en `dttcpe-server`).
- **Backend Bun.js** (`backend-bun.service`, puerto `8100`) para los módulos `/registros` y `/actas`.

> **Nota sobre `.htaccess`:** FrankenPHP está basado en **Caddy**, por lo que **no utiliza `.htaccess`**. Toda la configuración de rutas, bloqueo de archivos sensibles (`.git/`, `.env`, `deploy/`), página 404 personalizada (`alwaysdata.html`) y proxy inverso hacia `/api/*` se gestiona en [`Caddyfile`](Caddyfile).

## Estructura en el servidor (`dttcpe-server`)

```text
/opt/servidor/frontend/
├── .env                # Variables reales (FUERA de public/ y fuera de Git)
└── public/             # Este repositorio (web-frontend.git)
    ├── Caddyfile       # Configuración FrankenPHP sin secretos (versionada)
    ├── index.php
    ├── reservas/
    ├── catalogo/
    ├── registros/
    └── actas/
```

## Configuración

1. Crea `/opt/servidor/frontend/.env` (o `.env` local en desarrollo) a partir de [`.env.example`](.env.example):
   ```bash
   cp /opt/servidor/frontend/public/.env.example /opt/servidor/frontend/.env
   ```
2. Completa los valores reales en `.env` (nunca subas `.env` a Git ni escribas secretos en `Caddyfile`).
3. Opcionalmente ajusta en `.env`:
   - `SERVER_NAME` (por defecto `:8000`)
   - `SITE_ROOT` (en servidor `/opt/servidor/frontend/public`; en local `.`)
   - `BACKEND_URL` (por defecto `127.0.0.1:8100`)

## Ejecución local

A diferencia de Bun.js, FrankenPHP no lee `.env` automáticamente; exporta las variables antes de iniciar desde la raíz del repositorio:

```bash
set -a; source .env; set +a
frankenphp run --config ./Caddyfile
```

## Despliegue en Ubuntu Server con `systemd` (`frontend-php.service`)

### Opción rápida (script interactivo recomendado)

Ejecuta el asistente de terminal incluido, que instala FrankenPHP si falta, migra automáticamente las variables de un `Caddyfile` anterior hacia `/opt/servidor/frontend/.env`, valida `Caddyfile`, crea/reinicia `frontend-php.service` y verifica HTTP 200/404:

```bash
sudo bash deploy/setup.sh
```

### Opción manual

1. Copia la plantilla [`deploy/frontend-php.service.example`](deploy/frontend-php.service.example):
   ```bash
   sudo cp /opt/servidor/frontend/public/deploy/frontend-php.service.example /etc/systemd/system/frontend-php.service
   ```
2. Verifica usuario (`mediacolab`) y rutas, luego recarga y reinicia:
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable --now frontend-php.service
   sudo systemctl status frontend-php.service
   ```
3. Para recargar cambios en `Caddyfile` sin cortar conexiones o ver logs:
   ```bash
   sudo systemctl reload frontend-php.service
   journalctl -u frontend-php.service -f
   ```

## Proxy inverso público

Si publicas este servicio a través de un servidor externo con HTTPS, apunta el proxy inverso hacia `http://<IP_SERVIDOR_UBUNTU>:8000`. El `Caddyfile` ya confía en cabeceras `X-Forwarded-*` provenientes de rangos privados (`trusted_proxies static private_ranges`) y enruta internamente `/api/*` hacia el backend Bun.js en `127.0.0.1:8100`.
