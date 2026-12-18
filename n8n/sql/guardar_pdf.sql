-- =====================================================
-- AGNOSTICFLOW
-- Entregable 5 (AGNOSTIC-28): guardar la URI del PDF generado
-- =====================================================
-- Consulta que ejecuta el nodo "Guardar URI del PDF" cuando el
-- microservicio responde 201. Parámetros (nunca concatenados):
--   $1 tenant_id   $2 transaccion_id   $3 pdf_uri
--
-- Guarda la URI absoluta (file:///data/pdfs/{tenant_id}/{transaccion_id}.pdf),
-- pasa la transacción a DOC_GENERADO y deja un log INFO, todo en una sentencia.
--
-- Siempre devuelve una fila con "actualizadas" (0 o 1). Si es 0 (la
-- transacción ya no está en PROCESANDO o la URI llega vacía), el flujo
-- lanza la alerta al SysAdmin igual que si el UPDATE hubiera fallado.

WITH actualizada AS (
    UPDATE transacciones
    SET pdf_uri = $3::text,
        estado = 'DOC_GENERADO',
        error_http_code = NULL,
        updated_at = NOW()
    WHERE tenant_id = $1::uuid
      AND id = $2::uuid
      AND estado = 'PROCESANDO'
      AND NULLIF(btrim($3::text), '') IS NOT NULL
    RETURNING id, tenant_id, pdf_uri
),
log AS (
    INSERT INTO logs (tenant_id, transaccion_id, nivel, mensaje)
    SELECT tenant_id, id, 'INFO', 'PDF generado: ' || pdf_uri
    FROM actualizada
)
SELECT
    count(*)::int AS actualizadas,
    max(pdf_uri) AS pdf_uri
FROM actualizada
