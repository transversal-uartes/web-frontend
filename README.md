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

---

## Despliegue alternativo en Vercel (Opcional)

Este repositorio incluye [`Dockerfile.vercel`](Dockerfile.vercel), [`.dockerignore`](.dockerignore) y [`vercel.json`](vercel.json) para desplegar **FrankenPHP (PHP 8.5 + Caddy)** directamente en **Vercel Functions (Container Runtime / Vercel Container Registry)**.

### Pasos para desplegar en Vercel

1. **Despliega primero el repositorio `web-backend` en Vercel** y anota su URL pública (ej. `https://transversal-backend.vercel.app`).
2. **Importa este repositorio en Vercel:**
   - Dashboard de [Vercel](https://vercel.com) → **Add New → Project** → importa `transversal-uartes/web-frontend` (Vercel detectará automáticamente `Dockerfile.vercel` en la raíz), o desde CLI:
     ```bash
     npm i -g vercel
     vercel link
     ```
3. **Configura las Variables de Entorno** (*Project Settings → Environment Variables*):
   - **Conexión al backend:**
     - `BACKEND_URL` = `https://tu-backend.vercel.app` *(el `Caddyfile` reenvía `/api/*` hacia esa URL automáticamente)*
   - **Variables de los módulos PHP** (mismas que en `.env.example`):
     - `ADMIN_SECRET`
     - `PRONOMBRE_TECNICO`, `NOMBRE_TECNICO`, `CORREO_TECNICO`, `CORREOS_CC`
     - `AUTOR_SISTEMA`, `GITHUB_URL`
     - `INVENTARIO_CSV_URL` *(y `CSV_URL` con la misma URL mientras `catalogo/index.php` use `CSV_URL`)*
     - `GOOGLE_API_KEY` *(restringida por HTTP Referrer para tu dominio de Vercel en Google Cloud Console)*
   - *(No definas `SERVER_NAME` ni `SITE_ROOT` en Vercel: `Dockerfile.vercel` los asigna automáticamente al `$PORT` del contenedor y `/app`).*
4. **Desplegar:**
   - Con Git conectado se despliega automáticamente en cada `git push` a `main`, o manualmente con:
     ```bash
     vercel --prod
     ```
5. **Pruebas locales con Vercel CLI (requiere Docker corriendo):**
   ```bash
   vercel dev
   ```

### Notas importantes sobre Vercel Container Runtime
- **Plan Hobby ($0/mes):** incluye 10 GB/mes de almacenamiento en Vercel Container Registry (esta imagen FrankenPHP + fotos pesa ~200–350 MB).
- **Scale-to-zero:** tras 5 minutos sin tráfico en producción (30 s en preview) el contenedor se apaga, por lo que la primera carga tras inactividad tendrá un breve *cold start*.
- **Límite de respuesta HTTP:** 4.5 MB por archivo/respuesta en Vercel Functions (verifica que las fotos en `catalogo/img/` se mantengan por debajo de ese límite).
- **Persistencia:** el contenedor es *stateless* (solo lectura para los activos empaquetados); toda la persistencia de datos sigue viviendo en Google Sheets.
