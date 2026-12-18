#!/usr/bin/env bash
# Pruebas de extremo a extremo de la orquestación del PDF (E5 · AGNOSTIC-25/27/28):
# envían una inscripción real al webhook y siguen la transacción en la BBDD.
#
#   P5 Consistencia:  flujo completo -> DOC_GENERADO, pdf_uri absoluta guardada
#                     y el PDF existe en el volumen (visto desde n8n)
#   P6 Sin servicio:  pdf-generator parado -> FALLIDO_DOC, log ERROR y alerta
#   P7 Timeout 15 s:  pdf-generator congelado (docker pause) -> n8n corta a los
#                     15 s, FALLIDO_DOC y alerta
#   P8 Alerta UPDATE: el UPDATE de la URI falla (trigger temporal) -> log ERROR
#                     y alerta al SysAdmin
#
# La alerta se comprueba en la BBDD interna de n8n: cada fallo debe lanzar una
# ejecución del workflow "AgnosticFlow - Alertas SysAdmin" (Error Trigger).
#
# Deja datos del tenant demo (transacciones, logs y PDFs). Al terminar, vuelve
# a dejar pdf-generator en marcha y borra el trigger temporal aunque falle.
#
# Uso (desde la raíz del repo con el stack levantado, la migración 004 aplicada y
# los workflows desplegados):
#   ./n8n/scripts/probar_orquestacion.sh

set -euo pipefail

cd "$(dirname "$0")/../.."

set -a
# shellcheck disable=SC1091
. ./.env
set +a

: "${INGESTA_WEBHOOK_TOKEN:?Falta INGESTA_WEBHOOK_TOKEN en .env}"
URL="http://127.0.0.1:${N8N_PORT:-5678}/webhook/ingesta"
PAYLOAD=n8n/payloads/valido.json
TENANT=$(jq -r .tenant_id "$PAYLOAD")
ALERTAS_WF=afAlertasSysadmin

FALLOS=0
ok()    { echo "  PASS $*"; }
falla() { echo "  FAIL $*"; FALLOS=$((FALLOS + 1)); }

sql() {
    docker compose exec -T postgres \
        psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d agnosticflow -Atc "$1"
}
sql_n8n() {
    docker compose exec -T postgres \
        psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Atc "$1"
}

restaurar() {
    docker compose unpause pdf-generator >/dev/null 2>&1 || true
    docker compose start pdf-generator >/dev/null 2>&1 || true
    sql "DROP TRIGGER IF EXISTS trg_prueba_fallo_uri ON transacciones;
         DROP FUNCTION IF EXISTS prueba_fallo_uri();" >/dev/null 2>&1 || true
}
trap restaurar EXIT

# Tras una pausa el healthcheck puede seguir en "unhealthy" unos segundos
# (docker compose up --wait fallaría): se espera a que vuelva a "healthy".
esperar_pdf_generator() {
    docker compose start pdf-generator >/dev/null 2>&1
    local id
    id=$(docker compose ps -q pdf-generator)
    for _ in $(seq 1 60); do
        [ "$(docker inspect -f '{{.State.Health.Status}}' "$id")" = healthy ] && return 0
        sleep 1
    done
    echo "ERROR: pdf-generator no vuelve a estar healthy" >&2
    exit 1
}

alertas() {
    sql_n8n "SELECT count(*) FROM execution_entity WHERE \"workflowId\" = '$ALERTAS_WF'"
}

# enviar -> envía el payload válido y deja en $TX la transacción creada
enviar() {
    local desde codigo
    desde=$(sql "SELECT now()")
    codigo=$(curl -s -o /dev/null -w '%{http_code}' -m 10 -X POST \
        -H 'Content-Type: application/json' \
        -H "X-AgnosticFlow-Token: $INGESTA_WEBHOOK_TOKEN" \
        --data-binary "@$PAYLOAD" "$URL" || echo 000)
    TX=
    if [ "$codigo" != 202 ]; then
        falla "webhook -> HTTP $codigo (esperado 202)"
        return 1
    fi
    for _ in $(seq 1 50); do
        TX=$(sql "SELECT id FROM transacciones
                  WHERE tenant_id = '$TENANT' AND created_at >= '$desde'
                  ORDER BY created_at DESC LIMIT 1")
        [ -n "$TX" ] && return 0
        sleep 0.1
    done
    falla "no aparece la transacción en la BBDD"
    return 1
}

# esperar_estado ESTADO SEGUNDOS -> espera a que $TX llegue a ESTADO
esperar_estado() {
    local estado
    for _ in $(seq 1 $(($2 * 10))); do
        estado=$(sql "SELECT estado FROM transacciones WHERE id = '$TX'")
        [ "$estado" = "$1" ] && return 0
        case "$estado" in PENDIENTE|PROCESANDO) ;; *) break ;; esac
        sleep 0.1
    done
    falla "transacción $TX en estado $estado (esperado $1)"
    return 1
}

# esperar_alerta ANTES -> espera a que se ejecute el workflow de alertas
esperar_alerta() {
    for _ in $(seq 1 50); do
        [ "$(alertas)" -gt "$1" ] && return 0
        sleep 0.2
    done
    return 1
}

if ! curl -s -o /dev/null -m 5 "http://127.0.0.1:${N8N_PORT:-5678}/healthz"; then
    echo "ERROR: n8n no responde en el puerto ${N8N_PORT:-5678}" >&2
    exit 1
fi
if [ "$(sql "SELECT pg_get_constraintdef(oid) LIKE '%FALLIDO_DOC%'
             FROM pg_constraint WHERE conname = 'chk_transaccion_estado'")" != t ] ||
   [ "$(sql "SELECT count(*) FROM information_schema.columns
             WHERE table_name = 'transacciones' AND column_name = 'error_http_code'")" != 1 ]; then
    echo "ERROR: falta la migración 004 (estados del PDF y error_http_code)" >&2
    exit 1
fi
esperar_pdf_generator

echo "Webhook: $URL"

echo "P5 Consistencia (flujo completo)"
if enviar && esperar_estado DOC_GENERADO 20; then
    URI=$(sql "SELECT pdf_uri FROM transacciones WHERE id = '$TX'")
    ESPERADA="file:///data/pdfs/$TENANT/$TX.pdf"
    [ "$URI" = "$ESPERADA" ] && ok "pdf_uri guardada: $URI" || falla "pdf_uri = '$URI' (esperada $ESPERADA)"
    RUTA=${URI#file://}
    if docker compose exec -T n8n sh -c "head -c 5 '$RUTA'" 2>/dev/null | grep -q '%PDF-'; then
        ok "el PDF existe en el volumen y n8n lo lee: $RUTA"
    else
        falla "n8n no encuentra un PDF en $RUTA"
    fi
    LOG=$(sql "SELECT count(*) FROM logs WHERE transaccion_id = '$TX' AND nivel = 'INFO' AND mensaje LIKE 'PDF generado:%'")
    [ "$LOG" = 1 ] && ok "log INFO del PDF generado" || falla "logs INFO del PDF: $LOG (esperado 1)"
fi

echo "P6 Microservicio caído (fallo de conexión)"
ANTES=$(alertas)
docker compose stop pdf-generator >/dev/null 2>&1
if enviar && esperar_estado FALLIDO_DOC 20; then
    FILA=$(sql "SELECT coalesce(error_http_code::text, 'NULL'), coalesce(pdf_uri, 'NULL') FROM transacciones WHERE id = '$TX'")
    [ "$FILA" = "NULL|NULL" ] && ok "FALLIDO_DOC sin pdf_uri ni código HTTP (no hubo respuesta)" || falla "fila: $FILA"
    MOTIVO=$(sql "SELECT mensaje FROM logs WHERE transaccion_id = '$TX' AND nivel = 'ERROR'")
    [ -n "$MOTIVO" ] && ok "log ERROR: $MOTIVO" || falla "sin log ERROR"
    esperar_alerta "$ANTES" && ok "alerta al SysAdmin lanzada" || falla "no se ejecuta el workflow de alertas"
fi
esperar_pdf_generator

echo "P7 Timeout de 15 s"
ANTES=$(alertas)
docker compose pause pdf-generator >/dev/null
if enviar && esperar_estado FALLIDO_DOC 30; then
    SEG=$(sql "SELECT round(extract(epoch FROM updated_at - created_at))::int FROM transacciones WHERE id = '$TX'")
    if [ "$SEG" -ge 15 ] && [ "$SEG" -le 20 ]; then
        ok "n8n corta la conexión a los ${SEG} s y marca FALLIDO_DOC"
    else
        falla "FALLIDO_DOC a los ${SEG} s (esperado 15–20 s)"
    fi
    MOTIVO=$(sql "SELECT mensaje FROM logs WHERE transaccion_id = '$TX' AND nivel = 'ERROR'")
    [[ "$MOTIVO" == *timeout* ]] && ok "log ERROR: $MOTIVO" || falla "log ERROR: '$MOTIVO'"
    esperar_alerta "$ANTES" && ok "alerta al SysAdmin lanzada" || falla "no se ejecuta el workflow de alertas"
fi
docker compose unpause pdf-generator >/dev/null
esperar_pdf_generator

echo "P8 Alerta si no se puede guardar la URI"
sql "CREATE FUNCTION prueba_fallo_uri() RETURNS trigger LANGUAGE plpgsql AS \$\$
     BEGIN RAISE EXCEPTION 'Fallo forzado por probar_orquestacion.sh'; END; \$\$;
     CREATE TRIGGER trg_prueba_fallo_uri BEFORE UPDATE OF pdf_uri ON transacciones
         FOR EACH ROW EXECUTE FUNCTION prueba_fallo_uri();" >/dev/null
ANTES=$(alertas)
if enviar; then
    if esperar_alerta "$ANTES"; then
        ok "alerta al SysAdmin lanzada"
    else
        falla "no se ejecuta el workflow de alertas"
    fi
    FILA=$(sql "SELECT estado, coalesce(pdf_uri, 'NULL') FROM transacciones WHERE id = '$TX'")
    [ "$FILA" = "PROCESANDO|NULL" ] && ok "la transacción no queda como DOC_GENERADO ($FILA)" || falla "fila: $FILA"
    MOTIVO=$(sql "SELECT mensaje FROM logs WHERE transaccion_id = '$TX' AND nivel = 'ERROR'")
    [[ "$MOTIVO" == *"no se pudo guardar su URI"* ]] && ok "log ERROR: $MOTIVO" || falla "log ERROR: '$MOTIVO'"
fi
restaurar

echo
ULTIMA=$(sql_n8n "SELECT id, status FROM execution_entity WHERE \"workflowId\" = '$ALERTAS_WF' ORDER BY id DESC LIMIT 1")
echo "Última ejecución del workflow de alertas (id|estado): $ULTIMA"
echo "Avisos que no se pudieron enviar por email (sin SMTP quedan en logs):"
sql "SELECT created_at, left(mensaje, 160) FROM logs
     WHERE mensaje LIKE 'Alerta al SysAdmin no enviada%' ORDER BY created_at DESC LIMIT 4" | sed 's/^/    /'

echo
if [ "$FALLOS" -eq 0 ]; then
    echo "Todas las pruebas pasan"
else
    echo "$FALLOS prueba(s) fallan"
    exit 1
fi
