"""Pruebas de la API del generador de PDF (E4).

Solo usa la librería estándar: se ejecuta dentro del contenedor, que es el
único sitio desde el que se llega a la API (no publica puertos).
Lo lanza pdf-service/scripts/probar_pdf.sh.

  P1  GET /health                    -> 200
  P2  Payload válido con ñ, tildes y € -> 201, URI válida y PDF en disco
  P3  JSON mal formado, vacío, array -> 400 manejado
  P4  Faltan campos / valores malos  -> 400 con todos los errores
  P5  tenant_id con "../"            -> 400, no se escribe fuera del volumen
  P6  20 peticiones concurrentes     -> 20 x 201, 20 PDFs distintos
  P7  Rendimiento: 20 PDFs seguidos  -> media < 2,5 s
"""

import json
import os
import sys
import time
import urllib.error
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlparse

URL = os.environ.get("PDF_URL", "http://127.0.0.1:8000")
TENANT = "11111111-1111-4111-8111-111111111111"
LIMITE_MEDIA_S = 2.5
fallos = 0


def peticion(metodo, ruta, cuerpo=None):
    datos = cuerpo if isinstance(cuerpo, (bytes, type(None))) else json.dumps(cuerpo).encode()
    req = urllib.request.Request(URL + ruta, data=datos, method=metodo)
    if datos is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


def valido(**cambios):
    p = {
        "transaccion_id": str(uuid.uuid4()),
        "tenant_id": TENANT,
        "datos": {
            "empresa": "Gimnasio Peñalara S.L.",
            "nombre_completo": "Ana García Núñez",
            "dni_nie": "12345678Z",
            "telefono": "+34600123456",
            "email": "ana.garcia@example.com",
            "servicio": "Inscripción anual · cuota 30 €",
            "numero_socio": 42,
        },
    }
    p.update(cambios)
    return p


def comprobar(nombre, condicion, detalle=""):
    global fallos
    print(f"  [{'OK' if condicion else 'FALLO'}] {nombre}" + (f" — {detalle}" if detalle else ""))
    if not condicion:
        fallos += 1


def es_pdf(uri):
    ruta = urlparse(uri).path
    with open(ruta, "rb") as f:
        return f.read(5) == b"%PDF-"


print("P1 · Healthcheck")
estado, cuerpo = peticion("GET", "/health")
comprobar("GET /health -> 200", estado == 200, json.dumps(cuerpo))

print("P2 · Payload válido (ñ, tildes, €)")
p = valido()
estado, cuerpo = peticion("POST", "/generate", p)
uri = cuerpo.get("pdf_uri", "")
esperada = f"file:///data/pdfs/{TENANT}/{p['transaccion_id']}.pdf"
comprobar("201 GENERADO", estado == 201 and cuerpo.get("estado") == "GENERADO", f"HTTP {estado}")
comprobar("URI = /data/pdfs/{tenant_id}/{transaccion_id}.pdf", uri == esperada, uri)
comprobar("el fichero existe y es un PDF", uri and es_pdf(uri))

print("P3 · Cuerpos que no son un objeto JSON")
for nombre, cuerpo_raw in [
    ("JSON mal formado", b'{"tenant_id": "x",'),
    ("cuerpo vacío", b""),
    ("array", b"[1, 2]"),
    ("texto plano", b"hola"),
    ("UTF-8 inválido", b'{"a": "\xff"}'),
]:
    estado, cuerpo = peticion("POST", "/generate", cuerpo_raw)
    comprobar(f"{nombre} -> 400 RECHAZADO", estado == 400 and cuerpo.get("estado") == "RECHAZADO",
              json.dumps(cuerpo.get("errores"), ensure_ascii=False))

print("P4 · Campos que faltan o con valores no válidos")
p = valido()
del p["datos"]["email"]
del p["datos"]["telefono"]
estado, cuerpo = peticion("POST", "/generate", p)
campos = {e["campo"] for e in cuerpo.get("errores", [])}
comprobar("sin email ni teléfono -> 400 con los dos errores",
          estado == 400 and campos == {"datos.email", "datos.telefono"}, str(sorted(campos)))
p = valido(transaccion_id="no-es-uuid")
p["datos"].update(numero_socio=0, email="sin-arroba", nombre_completo="   ")
estado, cuerpo = peticion("POST", "/generate", p)
campos = {e["campo"] for e in cuerpo.get("errores", [])}
comprobar("4 valores no válidos -> 400 con los 4 errores", estado == 400 and len(campos) == 4,
          json.dumps(cuerpo.get("errores"), ensure_ascii=False))

print("P5 · Path traversal")
estado, cuerpo = peticion("POST", "/generate", valido(tenant_id="../../tmp"))
comprobar("tenant_id='../../tmp' -> 400", estado == 400)
comprobar("no se ha escrito nada en /tmp", not any(f.endswith(".pdf") for f in os.listdir("/tmp")))

print("P6 · 20 peticiones concurrentes")
cargas = [valido() for _ in range(20)]
with ThreadPoolExecutor(max_workers=20) as pool:
    resultados = list(pool.map(lambda c: peticion("POST", "/generate", c), cargas))
uris = {c.get("pdf_uri") for s, c in resultados if s == 201}
comprobar("20 x 201", all(s == 201 for s, _ in resultados), str([s for s, _ in resultados]))
comprobar("20 PDFs distintos y válidos", len(uris) == 20 and all(es_pdf(u) for u in uris))

print(f"P7 · Rendimiento (20 PDFs seguidos, media < {LIMITE_MEDIA_S} s)")
tiempos = []
for _ in range(20):
    inicio = time.perf_counter()
    estado, _ = peticion("POST", "/generate", valido())
    tiempos.append(time.perf_counter() - inicio)
    if estado != 201:
        comprobar("201 en la prueba de rendimiento", False, f"HTTP {estado}")
media = sum(tiempos) / len(tiempos)
comprobar(f"media {media:.3f} s · mín {min(tiempos):.3f} s · máx {max(tiempos):.3f} s",
          media < LIMITE_MEDIA_S)

sys.exit(1 if fallos else 0)
