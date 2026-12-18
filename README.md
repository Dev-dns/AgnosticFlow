# AgnosticFlow

[![CI](https://github.com/Dev-dns/AgnosticFlow/actions/workflows/ci.yml/badge.svg)](https://github.com/Dev-dns/AgnosticFlow/actions/workflows/ci.yml)

Middleware de automatización B2B multi-tenant con n8n y PostgreSQL en Docker.
Recibe por webhook los datos de cualquier formulario web, los valida y los
guarda en un esquema relacional aislado por tenant. Un microservicio aparte
genera el PDF de cada inscripción, y n8n guarda su URI en la BBDD o avisa al
SysAdmin si algo falla.

## Estado por entregable

| Entregable | Contenido | Estado |
|---|---|---|
| E2 | Esquema relacional multi-tenant + quality checks SQL | ✅ |
| E3 | Ingesta por webhook (autenticación, validación, 202/400, INSERT, logs) | ✅ |
| E4 | Microservicio generador de PDF (FastAPI + WeasyPrint, red interna) + CI | ✅ |
| E5 | Orquestación n8n → PDF → BBDD (timeout de 15 s, `FALLIDO_DOC`, alertas al SysAdmin) | ✅ |

## Estructura

```
AgnosticFlow/  (raíz del repositorio)
├── .github/                  # CI, CodeQL, Dependabot, CODEOWNERS y plantilla de PR
├── SECURITY.md               # cómo avisar de una vulnerabilidad
├── docker-compose.yml        # n8n + PostgreSQL 18 + pdf-generator en una red interna
├── .env.example              # variables necesarias (copiar a .env)
├── database/
│   ├── init/                 # migraciones; se ejecutan al crear el volumen
│   ├── seeds/                # datos de prueba (tenant demo)
│   └── tests/                # quality checks SQL (tests 1–15 y 20–24)
├── docs/
│   ├── payload.md            # contrato del payload de ingesta
│   ├── pdf-service.md        # contrato de la API de PDF
│   └── orquestacion.md       # flujo n8n → PDF → BBDD y alertas (E5)
├── pdf-service/              # microservicio generador de PDF (E4)
│   ├── Dockerfile
│   ├── app/                  # API (FastAPI), validación y plantilla A4
│   ├── tests/                # pruebas P1–P7 de la API
│   └── scripts/              # probar_pdf.sh: criterios de aceptación del E4
└── n8n/
    ├── workflows/            # workflows exportados (JSON versionado)
    ├── sql/                  # consultas que usan los nodos Postgres
    ├── payloads/             # payloads de ejemplo (válido e inválidos)
    ├── tests/                # pruebas de la consulta de inserción (16–19)
    └── scripts/              # credenciales, despliegue y pruebas (E3 y E5)
```

## Puesta en marcha

Requisitos: Docker con Compose, `jq` y `curl`. Todos los comandos se lanzan
desde la raíz del repositorio.

1. **Variables de entorno.** Copia `.env.example` a `.env` y rellena los secretos:

   ```bash
   cp .env.example .env
   openssl rand -hex 32   # para N8N_ENCRYPTION_KEY y para INGESTA_WEBHOOK_TOKEN
   ```

   Si el puerto 5678 ya está ocupado (por ejemplo, por otra instancia de n8n),
   cambia `N8N_PORT` en `.env`. Los scripts usan ese mismo valor.

2. **Levantar el stack.** La primera vez, PostgreSQL ejecuta las migraciones de
   `database/init/` (crea la base `agnosticflow`, separada de la interna de n8n)
   y se construye la imagen de `pdf-generator`:

   ```bash
   docker compose up -d --build
   ```

   Las migraciones solo se ejecutan con el volumen vacío. Para aplicar una
   migración nueva sobre una base ya creada, consulta su cabecera.

3. **Tenant de prueba.**

   ```bash
   docker compose exec -T postgres psql -U agnosticflow -d agnosticflow \
       < database/seeds/001_tenant_demo.sql
   ```

4. **Credenciales de n8n.** Crea en n8n la credencial de Postgres, la del token
   del webhook y la del SMTP de las alertas a partir de `.env` (ningún secreto
   queda en el repo ni en el workflow):

   ```bash
   ./n8n/scripts/importar_credenciales.sh
   ```

5. **Clave de la API de n8n.** Entra en `http://localhost:<N8N_PORT>`, crea la
   cuenta de propietario y genera una clave en *Settings → n8n API*. Guárdala
   en `.env` como `N8N_API_KEY`.

6. **Desplegar los workflows.** Crea o actualiza y publica en caliente el de
   alertas al SysAdmin y el de ingesta. Antes comprueba que la consulta de cada
   nodo Postgres coincide con su fichero de `n8n/sql/`:

   ```bash
   ./n8n/scripts/desplegar_workflow.sh
   ```

### Variables de entorno

| Variable | Para qué sirve |
|---|---|
| `POSTGRES_DB` | Base de datos interna de n8n (`n8n`). La de negocio, `agnosticflow`, la crea la migración 000. |
| `POSTGRES_USER` / `POSTGRES_PASSWORD` | Usuario de PostgreSQL, compartido por n8n y por la credencial de Postgres. |
| `N8N_PORT` | Puerto local de n8n (por defecto `5678`). |
| `N8N_ENCRYPTION_KEY` | Clave con la que n8n cifra las credenciales. Si cambia, n8n no puede descifrar las que ya existen. |
| `N8N_API_KEY` | Clave de la API pública de n8n. La usa `desplegar_workflow.sh`. |
| `INGESTA_WEBHOOK_TOKEN` | Valor que el cliente envía en la cabecera `X-AgnosticFlow-Token`. |
| `PDF_WORKERS` | Procesos de `pdf-generator` que generan PDFs en paralelo (por defecto `2`). |
| `ALERTA_EMAIL` | Destinatario de las alertas al SysAdmin. Lo pone `desplegar_workflow.sh`. |
| `SMTP_HOST` / `SMTP_PORT` / `SMTP_USER` / `SMTP_PASSWORD` / `SMTP_SECURE` | Servidor de correo de las alertas. Lo usa `importar_credenciales.sh`. Sin SMTP, la alerta queda en `logs` con nivel ERROR. |

## Flujo de ingesta (E3)

`POST /webhook/ingesta` con la cabecera `X-AgnosticFlow-Token`. El contrato
completo está en [`docs/payload.md`](docs/payload.md).

```
Webhook (Header Auth) → Validar payload → Comprobar tenant → Resultado validación → ¿Payload válido?
    ├─ sí → Responder 202 → Insertar ingesta  (cliente + transacción PENDIENTE + log INFO)
    └─ no → Responder 400 → Registrar rechazo (log WARN, sin datos personales)
```

- El webhook recibe el cuerpo en bruto, así que un JSON mal formado también
  devuelve 400 y queda en `logs` (si n8n lo interpretase, respondería 422 sin
  ejecutar el flujo).
- Con un payload válido se responde 202 antes del INSERT, así que el cliente
  no espera a la base de datos.
- Un 400 devuelve todos los errores a la vez y no inserta nada en `clientes`
  ni en `transacciones`.

## Generador de PDF (E4)

`pdf-generator` solo es accesible desde la red interna, en
`http://pdf-generator:8000`. El contrato completo está en
[`docs/pdf-service.md`](docs/pdf-service.md).

```
n8n ── POST /generate ──▶ pdf-generator ──▶ /data/pdfs/{tenant_id}/{transaccion_id}.pdf
    ◀── 201 { pdf_uri } ──┘                  (volumen pdf_data; n8n lo monta en solo lectura)
```

- Datos que faltan o JSON mal formado → `400` con todos los errores, sin que
  el contenedor se caiga ni se reinicie.
- Plantilla A4: logotipo a la derecha, Número de Socio, datos del cliente y del
  servicio, huecos para firma o sello y texto legal RGPD.
- Contenedor endurecido: sistema de ficheros en solo lectura (solo escribe en
  el volumen de PDFs y en `/tmp`), sin capacidades de Linux, `no-new-privileges`,
  usuario sin privilegios y límite de 1 GB de memoria.

## Orquestación del PDF (E5)

Tras el INSERT, el mismo workflow genera el PDF y guarda su URI. El detalle
está en [`docs/orquestacion.md`](docs/orquestacion.md).

```
Insertar ingesta → Preparar PDF (PENDIENTE → PROCESANDO) → Generar PDF (HTTP, timeout 15 s)
    ├─ 201 → Guardar URI del PDF (DOC_GENERADO + pdf_uri) ─ si falla o no actualiza → alerta
    └─ 4xx/5xx, timeout o sin conexión → Marcar FALLIDO_DOC (+ error_http_code) → alerta
alerta = Stop and Error → workflow «Alertas SysAdmin» (Error Trigger → email; si falla, log ERROR)
```

- `pdf_uri` guarda la ruta absoluta del PDF
  (`file:///data/pdfs/{tenant_id}/{transaccion_id}.pdf`).
- El nodo HTTP corta la conexión a los 15 s. Así un microservicio colgado no
  bloquea a n8n.
- Las alertas solo llevan identificadores (transacción, tenant, ejecución),
  nunca datos personales.
- Requiere la migración 004 (AGNOSTIC-26).

## Pruebas

```bash
# Quality checks del esquema (tests 1–15 y 20–24). Terminan en ROLLBACK.
for f in database/tests/*.sql; do
    docker compose exec -T postgres psql -U agnosticflow -d agnosticflow -q < "$f"
done

# Consulta de inserción de la ingesta (tests 16–19). Termina en ROLLBACK.
./n8n/scripts/probar_insertar_ingesta.sh

# Webhook de extremo a extremo (P0–P4 de AGNOSTIC-16). Deja datos del tenant demo.
./n8n/scripts/probar_webhook.sh

# Orquestación del PDF (P5–P8 del E5): URI guardada, caída, timeout de 15 s y
# alerta si falla el UPDATE. Para y congela pdf-generator un momento.
./n8n/scripts/probar_orquestacion.sh

# Generador de PDF: API (P1–P7), resiliencia, red interna y tamaño de imagen (E4).
# Deja PDFs de prueba en el volumen pdf_data.
./pdf-service/scripts/probar_pdf.sh
```

### Integración continua

`.github/workflows/ci.yml` levanta el stack completo con `docker compose` en
cada push y en cada PR, y pasa todas las pruebas anteriores salvo las del
webhook y la orquestación (necesitan la clave de la API de n8n). Las evidencias (salida de las
pruebas, `docker images`, `RestartCount`, hardening y un PDF de ejemplo) quedan
en el artefacto **evidencias-qa** de cada ejecución, en la pestaña *Actions*.

## Problemas frecuentes

| Síntoma | Causa y solución |
|---|---|
| `404 The requested webhook "POST ingesta" is not registered` | La petición está llegando a otro n8n en el mismo puerto, o el workflow no está publicado. Revisa `N8N_PORT` y vuelve a lanzar `desplegar_workflow.sh`. |
| `403 Authorization data is wrong!` | Falta la cabecera `X-AgnosticFlow-Token` o su valor no coincide con `INGESTA_WEBHOOK_TOKEN`. Si cambiaste el token, vuelve a lanzar `importar_credenciales.sh`. |
| `ERROR: la consulta del nodo "Insertar ingesta" no coincide…` | Se editó `n8n/sql/insertar_ingesta.sql` o el nodo, pero no los dos. Copia el `.sql` en el campo `query` del nodo dentro del JSON del workflow. |
| `ERROR: el servicio pdf-generator no está levantado` | Levanta el stack con `docker compose up -d --build`. Si cambiaste el código de `pdf-service/`, hace falta `--build` para reconstruir la imagen. |
| Una migración nueva no se aplica | Los scripts de `database/init/` solo se ejecutan con el volumen vacío. Aplícala a mano (el comando está en la cabecera de cada migración) o recrea el volumen con `docker compose down -v`, que **borra los datos**. |
| `Workflow "afAlertasSysadmin" is not active and cannot be executed` en los logs de n8n | En n8n 2.x el workflow de alertas también tiene que estar publicado. Vuelve a lanzar `desplegar_workflow.sh`, que publica los dos. |
| Las transacciones se quedan en `FALLIDO_DOC` con el log "No se pudo conectar con el microservicio de PDF" | `pdf-generator` está parado o reiniciándose. Revisa `docker compose ps` y `docker compose logs pdf-generator`. |
| `pdf-generator` en bucle con `exec /usr/local/bin/uvicorn: operation not permitted` | En algunos hosts (visto con kernel 7.0 + AppArmor), `no-new-privileges` impide cualquier `exec`. Como apaño local, un `docker-compose.override.yml` sin versionar con `security_opt: !reset []` en `pdf-generator`. |
