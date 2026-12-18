
-- =====================================================
-- AGNOSTICFLOW
-- ENTREGABLE 5: PRUEBAS DE LA MIGRACIÓN 004 (ESTADOS DEL PDF)
-- Base de datos: agnosticflow
-- =====================================================

BEGIN;

-- Datos comunes para todas las pruebas
CREATE TEMP TABLE ctx ON COMMIT DROP AS
WITH t AS (
    INSERT INTO tenants (nombre) VALUES ('TEST_E5')
    RETURNING id
),
c AS (
    INSERT INTO clientes (tenant_id, nombre, dni, telefono, email)
    SELECT id, 'Cliente TEST_E5', 'TEST-E5', '600000000', 'e5@example.com'
    FROM t
    RETURNING id AS cliente_id, tenant_id
)
SELECT tenant_id, cliente_id FROM c;


-- -----------------------------------------------------
-- TEST 20: ESTADOS NUEVOS DEL PDF
-- DOC_GENERADO, FALLIDO_DOC y ERROR_NOTIFICACION se aceptan
-- -----------------------------------------------------

DO $$
DECLARE
    v_tenant UUID;
    v_cliente UUID;
BEGIN
    SELECT tenant_id, cliente_id INTO v_tenant, v_cliente FROM ctx;

    INSERT INTO transacciones (tenant_id, cliente_id, servicio, canal_preferido, estado, pdf_uri)
    VALUES (v_tenant, v_cliente, 'Servicio', 'email', 'DOC_GENERADO', 'file:///data/pdfs/t/x.pdf');

    INSERT INTO transacciones (tenant_id, cliente_id, servicio, canal_preferido, estado, error_http_code)
    VALUES (v_tenant, v_cliente, 'Servicio', 'email', 'FALLIDO_DOC', 500);

    INSERT INTO transacciones (tenant_id, cliente_id, servicio, canal_preferido, estado)
    VALUES (v_tenant, v_cliente, 'Servicio', 'email', 'ERROR_NOTIFICACION');

    RAISE NOTICE 'PASS TEST 20: Estados DOC_GENERADO, FALLIDO_DOC y ERROR_NOTIFICACION aceptados';
EXCEPTION
    WHEN check_violation THEN
        RAISE EXCEPTION 'FAIL TEST 20: Se ha rechazado un estado nuevo del PDF (%)', SQLERRM;
END;
$$;


-- -----------------------------------------------------
-- TEST 21: ESTADO NO VÁLIDO
-- Un estado que no existe se sigue rechazando
-- -----------------------------------------------------

DO $$
DECLARE
    v_tenant UUID;
    v_cliente UUID;
BEGIN
    SELECT tenant_id, cliente_id INTO v_tenant, v_cliente FROM ctx;

    BEGIN
        INSERT INTO transacciones (tenant_id, cliente_id, servicio, canal_preferido, estado)
        VALUES (v_tenant, v_cliente, 'Servicio', 'email', 'FALLIDO - DOC');

        RAISE EXCEPTION 'FAIL TEST 21: Se ha permitido un estado no válido';
    EXCEPTION
        WHEN check_violation THEN
            RAISE NOTICE 'PASS TEST 21: Estado no válido rechazado';
    END;
END;
$$;


-- -----------------------------------------------------
-- TEST 22: CÓDIGO HTTP DEL ERROR
-- Solo se admiten códigos HTTP reales (100–599) o NULL
-- -----------------------------------------------------

DO $$
DECLARE
    v_tenant UUID;
    v_cliente UUID;
BEGIN
    SELECT tenant_id, cliente_id INTO v_tenant, v_cliente FROM ctx;

    BEGIN
        INSERT INTO transacciones (tenant_id, cliente_id, servicio, canal_preferido, estado, error_http_code)
        VALUES (v_tenant, v_cliente, 'Servicio', 'email', 'FALLIDO_DOC', 999);

        RAISE EXCEPTION 'FAIL TEST 22: Se ha permitido un código HTTP no válido';
    EXCEPTION
        WHEN check_violation THEN
            RAISE NOTICE 'PASS TEST 22: Código HTTP fuera de rango rechazado';
    END;
END;
$$;


-- -----------------------------------------------------
-- TEST 23: FALLO SIN RESPUESTA
-- Timeout o sin conexión: FALLIDO_DOC con error_http_code NULL
-- -----------------------------------------------------

DO $$
DECLARE
    v_tenant UUID;
    v_cliente UUID;
    v_id UUID;
BEGIN
    SELECT tenant_id, cliente_id INTO v_tenant, v_cliente FROM ctx;

    INSERT INTO transacciones (tenant_id, cliente_id, servicio, canal_preferido, estado)
    VALUES (v_tenant, v_cliente, 'Servicio', 'email', 'PROCESANDO')
    RETURNING id INTO v_id;

    UPDATE transacciones
    SET estado = 'FALLIDO_DOC', error_http_code = NULL
    WHERE id = v_id;

    RAISE NOTICE 'PASS TEST 23: FALLIDO_DOC sin código HTTP (timeout) aceptado';
END;
$$;


-- -----------------------------------------------------
-- TEST 24: CONSISTENCIA DEL PDF
-- No se puede marcar DOC_GENERADO sin pdf_uri
-- -----------------------------------------------------

DO $$
DECLARE
    v_tenant UUID;
    v_cliente UUID;
    v_id UUID;
BEGIN
    SELECT tenant_id, cliente_id INTO v_tenant, v_cliente FROM ctx;

    INSERT INTO transacciones (tenant_id, cliente_id, servicio, canal_preferido, estado)
    VALUES (v_tenant, v_cliente, 'Servicio', 'email', 'PROCESANDO')
    RETURNING id INTO v_id;

    BEGIN
        UPDATE transacciones SET estado = 'DOC_GENERADO', pdf_uri = '  ' WHERE id = v_id;

        RAISE EXCEPTION 'FAIL TEST 24: Se ha permitido DOC_GENERADO sin pdf_uri';
    EXCEPTION
        WHEN check_violation THEN
            RAISE NOTICE 'PASS TEST 24: DOC_GENERADO sin pdf_uri rechazado';
    END;
END;
$$;


-- -----------------------------------------------------
-- FINALIZACION
-- Revertir todos los datos temporales de las pruebas
-- -----------------------------------------------------

ROLLBACK;

DO $$
BEGIN
    RAISE NOTICE '=====================================';
    RAISE NOTICE 'TODAS LAS PRUEBAS DE LA MIGRACION 004 HAN FINALIZADO';
    RAISE NOTICE '=====================================';
END;
$$;
