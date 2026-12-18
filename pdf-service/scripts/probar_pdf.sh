#!/usr/bin/env bash
# Pruebas del microservicio generador de PDF (E4 · AGNOSTIC-18/19/20/21).
#
# Comprueba los criterios de aceptación del E4 y deja las evidencias en la
# salida estándar:
#   - API: P1–P7 de pdf-service/tests/pruebas_api.py (dentro del contenedor)
#   - Resiliencia: el contenedor sigue en marcha y no se ha reiniciado
#   - Aislamiento: no publica puertos y n8n llega a él por la red interna
#   - Optimización: la imagen pesa menos de 500 MB
#
# Uso (desde la raíz del repo, con el stack levantado):
#   ./pdf-service/scripts/probar_pdf.sh
# Deja PDFs de prueba en el volumen pdf_data, en la carpeta del tenant demo.

set -euo pipefail
cd "$(dirname "$0")/../.."

SERVICIO=pdf-generator
LIMITE_MB=500
fallos=0

ok()    { echo "  [OK] $*"; }
fallo() { echo "  [FALLO] $*"; fallos=$((fallos + 1)); }

contenedor=$(docker compose ps -q "$SERVICIO")
if [[ -z "$contenedor" ]]; then
    echo "ERROR: el servicio $SERVICIO no está levantado (docker compose up -d)" >&2
    exit 1
fi
reinicios_antes=$(docker inspect -f '{{.RestartCount}}' "$contenedor")
inicio_antes=$(docker inspect -f '{{.State.StartedAt}}' "$contenedor")

echo "== Pruebas de la API (dentro del contenedor) =="
docker compose exec -T "$SERVICIO" python - < pdf-service/tests/pruebas_api.py || fallos=$((fallos + 1))

echo "== Resiliencia: el contenedor no se ha caído ni reiniciado =="
reinicios=$(docker inspect -f '{{.RestartCount}}' "$contenedor")
inicio=$(docker inspect -f '{{.State.StartedAt}}' "$contenedor")
estado=$(docker inspect -f '{{.State.Status}} {{.State.Health.Status}}' "$contenedor")
if [[ "$reinicios" == "$reinicios_antes" && "$inicio" == "$inicio_antes" ]]; then
    ok "reinicios: $reinicios (antes $reinicios_antes), arrancado en $inicio"
else
    fallo "el contenedor se ha reiniciado ($reinicios_antes -> $reinicios)"
fi
[[ "$estado" == "running healthy" ]] && ok "estado: $estado" || fallo "estado: $estado"

echo "== Aislamiento: solo accesible desde la red interna =="
publicados=$(docker inspect -f '{{json .NetworkSettings.Ports}}' "$contenedor")
if [[ "$publicados" != *HostPort* ]]; then
    ok "sin puertos publicados en el host: $publicados"
else
    fallo "publica puertos en el host: $publicados"
fi
if docker compose exec -T n8n wget -qO- "http://$SERVICIO:8000/health" >/dev/null 2>&1; then
    ok "n8n llega a http://$SERVICIO:8000/health"
else
    fallo "n8n no llega a http://$SERVICIO:8000/health"
fi
if docker compose exec -T n8n sh -c 'test -r /data/pdfs && ! touch /data/pdfs/.escritura 2>/dev/null'; then
    ok "n8n ve /data/pdfs en solo lectura"
else
    fallo "n8n no ve /data/pdfs o puede escribir en él"
fi

echo "== Optimización: tamaño de la imagen =="
imagen=$(docker inspect -f '{{.Image}}' "$contenedor")
bytes=$(docker image inspect -f '{{.Size}}' "$imagen")
mb=$((bytes / 1000 / 1000))
if (( mb < LIMITE_MB )); then ok "imagen: $mb MB (< $LIMITE_MB MB)"; else fallo "imagen: $mb MB (>= $LIMITE_MB MB)"; fi

echo
if (( fallos )); then
    echo "RESULTADO: $fallos bloque(s) con fallos"
    exit 1
fi
echo "RESULTADO: todas las pruebas OK"
