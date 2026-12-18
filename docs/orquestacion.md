# Orquestación del PDF (E5)

Después de guardar la inscripción (E3), el mismo workflow de n8n llama al
microservicio de PDF (E4), guarda en la BBDD la URI del documento generado y,
si algo falla, marca la transacción y avisa al SysAdmin.

Requisitos: RF-03, RF-04 · CU-02. Tareas: AGNOSTIC-25, 27 y 28. Necesita la
migración 004 (AGNOSTIC-26): estados `DOC_GENERADO` y `FALLIDO_DOC` y la
columna `transacciones.error_http_code`.

## Flujo

```
… Responder 202 → Insertar ingesta → Preparar PDF → Generar PDF (HTTP, 15 s)
                                                     ├─ 201 → Guardar URI del PDF → ¿URI guardada?
                                                     │                               ├─ sí → fin (DOC_GENERADO)
                                                     │                               └─ no → Registrar alerta URI → Alerta: URI no guardada
                                                     ├─ 4xx/5xx ─┐                        (también si el UPDATE falla)
                                                     └─ timeout / sin conexión → Clasificar fallo → Marcar FALLIDO_DOC → Alerta: fallo del PDF

Alerta: … (Stop and Error) ──▶ workflow «AgnosticFlow - Alertas SysAdmin»
                               Error Trigger → Preparar alerta → Email al SysAdmin
                                                                  └─ si el SMTP falla → log ERROR
```

| Nodo | Tipo | Qué hace |
|---|---|---|
| Preparar PDF | Postgres | [`preparar_pdf.sql`](../n8n/sql/preparar_pdf.sql): pasa la transacción de `PENDIENTE` a `PROCESANDO` y devuelve los datos del documento (empresa, cliente, servicio, Nº de Socio, fecha de alta). Si la transacción ya no está `PENDIENTE`, no devuelve filas y el flujo termina. |
| Generar PDF | HTTP Request | `POST http://pdf-generator:8000/generate` con el contrato de [`pdf-service.md`](pdf-service.md). **Timeout de 15 000 ms.** Las respuestas 4xx/5xx salen por la salida normal con su `statusCode`; el timeout y los fallos de conexión, por la salida de error. |
| ¿PDF generado? | IF | `statusCode === 201` y `pdf_uri` no vacía. |
| Guardar URI del PDF | Postgres | [`guardar_pdf.sql`](../n8n/sql/guardar_pdf.sql): guarda `pdf_uri`, pasa a `DOC_GENERADO` y deja un log INFO. Devuelve `actualizadas` (0 o 1). |
| ¿URI guardada? | IF | `actualizadas === 1`. Si es 0, o si el UPDATE falla, se alerta. |
| Registrar alerta URI | Postgres | Log ERROR con la URI que no se pudo guardar y el motivo. |
| Clasificar fallo | Code | Código HTTP (o NULL si no hubo respuesta), motivo para el log y resumen para la alerta. |
| Marcar FALLIDO_DOC | Postgres | [`marcar_fallido_doc.sql`](../n8n/sql/marcar_fallido_doc.sql): `FALLIDO_DOC`, `error_http_code` y log ERROR con el motivo. |
| Alerta: … | Stop and Error | Termina la ejecución con error, lo que lanza el workflow de alertas. |

## Estados de la transacción

```
PENDIENTE ──(Preparar PDF)──▶ PROCESANDO ──201 + UPDATE──▶ DOC_GENERADO
                                   │
                                   ├──4xx/5xx, timeout o sin conexión──▶ FALLIDO_DOC (+ error_http_code)
                                   └──UPDATE de la URI falla──▶ se queda en PROCESANDO (+ alerta)
```

- `pdf_uri` es la ruta absoluta del fichero:
  `file:///data/pdfs/{tenant_id}/{transaccion_id}.pdf`. n8n monta el volumen
  en la misma ruta (solo lectura), así que la URI vale en los dos contenedores.
- `error_http_code` guarda el código que devolvió el microservicio (400, 500…).
  Es NULL cuando no hubo respuesta (timeout o sin conexión). El motivo exacto
  queda en `logs`.
- Una transacción que se queda en `PROCESANDO` tiene el PDF en el volumen, pero
  sin URI en la BBDD. La alerta y el log ERROR llevan la URI para corregirla a
  mano. Los reintentos automáticos llegan en el E8.

## Alertas al SysAdmin

El workflow de ingesta tiene como *Error workflow* a
`AgnosticFlow - Alertas SysAdmin` ([`alertas_sysadmin.json`](../n8n/workflows/alertas_sysadmin.json)).
Este salta con cualquier ejecución que termine en error: los dos nodos
*Stop and Error* del E5 y también cualquier fallo inesperado de otro nodo.

- Envía un email (credencial SMTP `SMTP alertas`) a `ALERTA_EMAIL`. El asunto
  lleva el workflow y el nodo, y el cuerpo la transacción, el tenant y la
  ejecución. **Nunca lleva datos personales del cliente.**
- Si el email no se puede enviar, la alerta queda en `logs` con nivel ERROR
  (`Alerta al SysAdmin no enviada por email (…)`).
- En n8n 2.x el workflow de alertas también tiene que estar publicado:
  `desplegar_workflow.sh` publica los dos.

Variables del `.env`: `ALERTA_EMAIL` (destinatario, lo pone
`desplegar_workflow.sh`), y `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`,
`SMTP_PASSWORD` y `SMTP_SECURE` (los usa `importar_credenciales.sh`).

## Pruebas

`./n8n/scripts/probar_orquestacion.sh` envía inscripciones reales al webhook y
fuerza cada fallo. Para y congela `pdf-generator` y lo deja en marcha al acabar.

| Prueba | Cómo se fuerza | Esperado |
|---|---|---|
| P5 Consistencia | Flujo normal | `DOC_GENERADO`, `pdf_uri` absoluta, el PDF existe en el volumen (visto desde n8n) y log INFO |
| P6 Sin servicio | `docker compose stop pdf-generator` | `FALLIDO_DOC`, `error_http_code` NULL, log ERROR y alerta |
| P7 Timeout 15 s | `docker compose pause pdf-generator` (acepta la conexión y no responde) | n8n corta a los 15 s, `FALLIDO_DOC`, log ERROR "timeout" y alerta |
| P8 Alerta UPDATE | Trigger temporal que hace fallar el UPDATE de `pdf_uri` | Alerta, log ERROR con la URI, la transacción no queda como `DOC_GENERADO` |

La alerta se comprueba en la BBDD interna de n8n: cada fallo tiene que crear
una ejecución del workflow de alertas.
