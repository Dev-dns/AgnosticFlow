-- =====================================================
-- AGNOSTICFLOW
-- Entregable 5 (AGNOSTIC-26): estados del PDF y código HTTP del error
-- Base de datos: agnosticflow
-- =====================================================
--
-- La orquestación del E5 (n8n → microservicio de PDF → BBDD) necesita:
--   * Estados nuevos en transacciones:
--       DOC_GENERADO        el PDF existe y su URI está en pdf_uri
--       FALLIDO_DOC         el microservicio respondió con error, no respondió
--                           en 15 s o no se pudo conectar ("Fallido - Doc")
--       ERROR_NOTIFICACION  reservado para el E6 (falla WhatsApp y Email)
--   * transacciones.error_http_code: el código que devolvió el microservicio
--     (400, 500...). NULL cuando no hubo respuesta (timeout o sin conexión).
--   * pdf_uri ya existe desde 001_init.sql: no se crea.
--
-- Además, la BBDD no deja marcar una transacción como DOC_GENERADO sin
-- pdf_uri (criterio de consistencia del E5).
--
-- Este script se ejecuta solo en volúmenes nuevos. En una BBDD que ya
-- existe, hay que lanzarlo a mano:
--   docker compose exec -T postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"' \
--       < database/init/004_estados_pdf.sql

\connect agnosticflow

BEGIN;

-- 1. ESTADOS DE LA TRANSACCIÓN

ALTER TABLE transacciones
    DROP CONSTRAINT chk_transaccion_estado;

ALTER TABLE transacciones
    ADD CONSTRAINT chk_transaccion_estado
        CHECK (estado IN (
            'PENDIENTE',
            'PROCESANDO',
            'DOC_GENERADO',
            'FALLIDO_DOC',
            'COMPLETADO',
            'ERROR_NOTIFICACION',
            'ERROR'
        ));

-- 2. CÓDIGO HTTP DEL ERROR

ALTER TABLE transacciones
    ADD COLUMN error_http_code SMALLINT;

ALTER TABLE transacciones
    ADD CONSTRAINT chk_transaccion_error_http_code
        CHECK (error_http_code IS NULL OR error_http_code BETWEEN 100 AND 599);

COMMENT ON COLUMN transacciones.error_http_code IS
    'Código HTTP del último fallo del microservicio de PDF. NULL si no hubo respuesta (timeout o sin conexión).';

-- 3. CONSISTENCIA: DOC_GENERADO SIEMPRE CON pdf_uri

ALTER TABLE transacciones
    ADD CONSTRAINT chk_transaccion_doc_con_uri
        CHECK (estado <> 'DOC_GENERADO' OR NULLIF(btrim(pdf_uri), '') IS NOT NULL);

-- 4. ÍNDICE PARA LOCALIZAR LOS FALLOS DEL PDF (consultas de QA y rescate del E9)

CREATE INDEX idx_transacciones_fallido_doc
    ON transacciones USING BTREE (tenant_id, created_at)
    WHERE estado = 'FALLIDO_DOC';

COMMIT;
