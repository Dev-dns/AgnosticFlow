-- =====================================================
-- AGNOSTICFLOW
-- Entregable 5 (AGNOSTIC-28): el PDF no se pudo generar
-- =====================================================
-- Consulta que ejecuta el nodo "Marcar FALLIDO_DOC" cuando el microservicio
-- responde con un error (4xx/5xx), no responde en 15 s o no se puede
-- conectar con él (CU-02, flujo alternativo). Parámetros:
--   $1 tenant_id   $2 transaccion_id
--   $3 error_http_code (NULL si no hubo respuesta: timeout o conexión)
--   $4 motivo (sin datos personales; va a logs)
--
-- Pasa la transacción a FALLIDO_DOC, guarda el código HTTP y deja un log
-- ERROR. Después el flujo avisa al SysAdmin.

WITH actualizada AS (
    UPDATE transacciones
    SET estado = 'FALLIDO_DOC',
        error_http_code = $3::integer,
        updated_at = NOW()
    WHERE tenant_id = $1::uuid
      AND id = $2::uuid
      AND estado = 'PROCESANDO'
    RETURNING id, tenant_id
),
log AS (
    INSERT INTO logs (tenant_id, transaccion_id, nivel, mensaje)
    SELECT tenant_id, id, 'ERROR', $4::text
    FROM actualizada
)
SELECT count(*)::int AS actualizadas
FROM actualizada
