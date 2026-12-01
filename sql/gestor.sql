-- Esquema del gestor documental: solo las tablas del esquema `gestor`.
-- Idempotente: se aplica en cada arranque. Es el mismo SQL que la parte del gestor de
-- `backend/sql/001_esquema.sql` en el repositorio expedientes-ia; en local los dos comparten base.

CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE SCHEMA IF NOT EXISTS gestor;

CREATE TABLE IF NOT EXISTS gestor.expedientes (
    id                    text PRIMARY KEY,
    numero_procedimiento  text UNIQUE NOT NULL,
    titulo                text NOT NULL,
    partes                jsonb NOT NULL,
    grupo                 text NOT NULL,
    resumen               text NOT NULL,
    resumen_embedding     vector(768)
);

CREATE INDEX IF NOT EXISTS expedientes_embedding_hnsw
    ON gestor.expedientes USING hnsw (resumen_embedding vector_cosine_ops);

CREATE TABLE IF NOT EXISTS gestor.documentos (
    id                     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    nombre_archivo         text NOT NULL,
    pdf                    bytea NOT NULL,
    texto                  text NOT NULL,
    numeros_procedimiento  text[] NOT NULL DEFAULT '{}',
    nifs                   text[] NOT NULL DEFAULT '{}',
    grupos_permitidos      text[] NOT NULL,
    subido_por             text NOT NULL,
    estado                 text NOT NULL DEFAULT 'bandeja',
    expediente_id          text REFERENCES gestor.expedientes(id),
    tipo_documento         text,
    archivado_por          text,
    archivado_en           timestamptz,
    creado                 timestamptz NOT NULL DEFAULT now()
);
