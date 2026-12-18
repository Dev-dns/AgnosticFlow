-- =====================================================
-- AGNOSTICFLOW
-- Entregable 5 (AGNOSTIC-25): preparar la generación del PDF
-- =====================================================
-- Consulta que ejecuta el nodo "Preparar PDF" justo después de
-- "Insertar ingesta". Parámetros (nunca concatenados):
--   $1 tenant_id   $2 transaccion_id
--
-- Pasa la transacción de PENDIENTE a PROCESANDO y devuelve, en la misma
-- sentencia, los datos que necesita el microservicio de PDF
-- (docs/pdf-service.md). Se leen de la BBDD y no del payload porque si el
-- cliente ya existía, su nombre y su Número de Socio son los guardados.
--
-- Solo cambia una transacción PENDIENTE: si se repite la ejecución (o ya
-- la está procesando otra), no devuelve filas y el flujo se para ahí.

WITH preparada AS (
    UPDATE transacciones t
    SET estado = 'PROCESANDO',
        updated_at = NOW()
    WHERE t.tenant_id = $1::uuid
      AND t.id = $2::uuid
      AND t.estado = 'PENDIENTE'
    RETURNING t.id, t.tenant_id, t.cliente_id, t.servicio, t.created_at
)
SELECT
    p.id AS transaccion_id,
    p.tenant_id,
    te.nombre AS empresa,
    c.nombre AS nombre_completo,
    c.dni AS dni_nie,
    c.telefono,
    c.email,
    p.servicio,
    c.numero_socio,
    to_char(p.created_at AT TIME ZONE 'Europe/Madrid', 'YYYY-MM-DD') AS fecha_alta
FROM preparada p
JOIN clientes c ON c.tenant_id = p.tenant_id AND c.id = p.cliente_id
JOIN tenants te ON te.id = p.tenant_id
