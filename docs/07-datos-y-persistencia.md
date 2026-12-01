# 7. Datos y persistencia

Este apartado describe dónde guarda el gestor lo que sabe: el esquema `gestor` de Postgres, las funciones que lo leen y lo escriben, cómo se prepara la base al arrancar y qué obliga a hacer el compartir base con `expedientes-ia` en local. Es para quien vaya a cambiar una tabla, una consulta o el arranque. Cómo llegan los documentos está en [6. La bandeja y la extracción del texto](06-bandeja-y-extraccion.md); quién puede ver qué, en [4. El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md).

## El esquema `gestor`

Todo está en `sql/gestor.sql`, que es idempotente: se aplica en cada arranque y todo va con `IF NOT EXISTS`. Es el mismo SQL que la parte del gestor de `backend/sql/001_esquema.sql` de `expedientes-ia`.

```sql
CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE SCHEMA IF NOT EXISTS gestor;
```

`vector` es pgvector (columna `vector(768)` e índice HNSW); `pgcrypto` aporta `gen_random_uuid()`, el valor por defecto del identificador de los documentos (desde Postgres 13 la función también viene de serie).

### `gestor.expedientes`

```sql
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
```

`partes` es una lista JSON de objetos con `nombre` y `nif`. `grupo` es el grupo de Entra ID que puede ver el expediente. El índice HNSW usa distancia coseno (`vector_cosine_ops`).

### `gestor.documentos`

```sql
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
```

Un documento nace en `estado = 'bandeja'` y sin expediente. Al archivarlo pasa a `archivado` y se rellenan `expediente_id`, `tipo_documento`, `archivado_por` y `archivado_en`. `grupos_permitidos` y `subido_por` salen del token de quien lo sube.

```mermaid
erDiagram
    EXPEDIENTES ||--o{ DOCUMENTOS : "archiva"
    EXPEDIENTES {
        text id PK
        text numero_procedimiento UK
        text titulo
        jsonb partes
        text grupo
        text resumen
        vector resumen_embedding "768 dimensiones, índice HNSW"
    }
    DOCUMENTOS {
        uuid id PK
        text nombre_archivo
        bytea pdf
        text texto
        text_array numeros_procedimiento
        text_array nifs
        text_array grupos_permitidos
        text subido_por
        text estado "bandeja o archivado"
        text expediente_id FK "nulo hasta archivar"
        text tipo_documento
        text archivado_por
        timestamptz archivado_en
        timestamptz creado
    }
```

## Los modelos del dominio

`src/dominio/modelos.ts` define lo que cruza la frontera con MCP.

| Elemento | Qué es |
| --- | --- |
| `TIPOS_DOCUMENTO` | `demanda`, `contestacion`, `sentencia`, `auto`, `providencia`, `diligencia`, `escrito`, `contrato` y `otro`, los mismos que en Python |
| `Candidato` | Un expediente candidato: `id`, `numero_procedimiento`, `titulo`, `nifs`, `grupo` y `puntuacion`. Sus campos en snake_case son el contrato JSON de MCP |
| `MAX_CANDIDATOS` | 5: el máximo que devuelve una búsqueda |

`src/dominio/repositorio.ts` añade `FilaDocumento` (el documento sin el PDF), `ExpedienteNuevo` y el error `DocumentoYaArchivado`.

## El repositorio SQL

`src/dominio/repositorio.ts` es el único sitio con SQL de negocio. Todas las consultas van parametrizadas. No comprueba permisos de quien llama (eso lo hace el servidor MCP con el token ya validado); lo que sí garantiza es que la búsqueda nunca sale de los grupos que se guardaron con el documento.

| Función | Qué hace |
| --- | --- |
| `guardarDocumento` | Inserta el documento en la bandeja y devuelve su id. Calcula aquí los números de procedimiento y los NIF a partir del texto, y guarda los grupos sin duplicados y ordenados |
| `obtenerDocumento` | Datos del documento sin el PDF; `null` si no existe o si el id no es un UUID válido |
| `buscarExpedientes` | Hasta cinco candidatos para un documento, entre los expedientes de sus grupos |
| `describirExpedientes` | Datos de los expedientes pedidos, en el orden pedido; los inexistentes se omiten. Con `grupos = null` no filtra; con un conjunto, solo los de esos grupos. La `puntuacion` vale 0 |
| `archivar` | Archiva el documento en un expediente, de forma idempotente y sin carreras |
| `insertarExpediente` | Crea el expediente con el embedding de su resumen, o lo actualiza si ya existe (`ON CONFLICT (id) DO UPDATE`) |
| `normalizarNif` | Mayúsculas y sin guiones ni espacios |

Un identificador que no es un UUID se trata como inexistente (`uuidValido`) en lugar de llegar a Postgres y provocar un error de tipo.

### La búsqueda de expedientes

No es una búsqueda híbrida que mezcle puntuaciones: es una **ordenación en dos niveles** dentro de una sola consulta.

1. **Filtro de permisos.** Se une el documento con los expedientes y solo pasan los que cumplen `e.grupo = ANY(d.grupos_permitidos)`. El filtro está en el `WHERE`, antes de ordenar.
2. **Coincidencia exacta** (`exacto`): el número de procedimiento es igual al que se pasa, o algún NIF de las partes (normalizado) está entre los NIF pasados.
3. **Similitud** coseno entre el vector de la consulta y `resumen_embedding`: `coalesce(1 - (e.resumen_embedding <=> $4::vector), 0)`.

```sql
     SELECT id, numero_procedimiento, titulo, partes, grupo, exacto, similitud
     FROM visibles
     ORDER BY exacto DESC, similitud DESC, id
     LIMIT $5
```

Los exactos van siempre primero y con puntuación `1.0`; el resto, ordenados por similitud, con esa similitud como puntuación. El `id` desempata para que el orden sea estable. El límite es el pedido o `MAX_CANDIDATOS`, el que sea menor. Un vector que no tiene 768 posiciones lanza un error antes de consultar. Los tests están en `src/dominio/repositorio.test.ts` (`exacto por número y luego por similitud`, `exacto por NIF normalizado`, `por similitud coseno`, `nunca sale de los grupos del documento`).

> [!NOTE]
> La consulta ordena por `exacto` antes que por similitud, así que no se apoya en el índice HNSW para elegir los resultados. El índice existe en el esquema porque es el mismo que crea `expedientes-ia`.

### El archivado sin duplicados

`archivar` evita archivar un documento dos veces, o en dos expedientes distintos, con una transacción y un bloqueo de fila:

```mermaid
sequenceDiagram
    participant H as Herramienta MCP
    participant R as archivar
    participant P as Postgres
    H->>R: documento, expediente, tipo, quién
    R->>P: BEGIN
    R->>P: SELECT expediente_id ... FOR UPDATE
    alt El documento no existe
        R->>P: ROLLBACK
        R-->>H: Error documento_no_encontrado
    else Sin expediente todavía
        R->>P: UPDATE estado archivado y datos
        R->>P: COMMIT
        R-->>H: true
    else Ya en este expediente
        R->>P: COMMIT
        R-->>H: false
    else Ya en otro expediente
        R->>P: ROLLBACK
        R-->>H: DocumentoYaArchivado
    end
```

- `SELECT ... FOR UPDATE` bloquea la fila: dos llamadas a la vez se ponen en cola y la segunda ya ve el resultado de la primera. El test `dos llamadas a la vez lo archivan una sola vez` lo comprueba.
- Repetir la llamada con el mismo expediente no cambia nada y devuelve `false` (idempotente).
- Si el documento ya está en otro expediente, lanza `DocumentoYaArchivado`, con el mensaje `ya_archivado_en_otro_expediente`; no se mueve.
- Cualquier error hace `ROLLBACK` y la conexión se devuelve al pool.

## `src/db.ts`: el pool y la preparación de la base

### El pool

`crearPool(url)` crea un `pg.Pool` con un cliente propio (`ClienteConVector`) que registra el tipo `vector` de pgvector en cada conexión nueva, antes de dársela al pool. Si la extensión aún no existe (base nueva), el registro se deja para después de aplicar el esquema. El pool escucha su evento `error`: una conexión ociosa cortada por Postgres tumbaría el proceso si nadie lo escuchara.

### El esquema bajo un cerrojo consultivo

`arrancarGestor` (`src/arranque.ts`) hace, en este orden: leer los ajustes, `comprobarConfigAzure`, crear el pool y ejecutar `aplicarEsquema` dentro de `conCerrojoDeArranque`. Solo después empieza a escuchar.

| Constante | Valor | Para qué |
| --- | --- | --- |
| `CLAVE_CERROJO_ARRANQUE` | `73_102_026` | La clave del cerrojo; la misma que usa Python |
| `PAUSA_CERROJO_MS` | 200 | Espera entre intentos |
| `PLAZO_CERROJO_MS` | 60 000 | Tiempo máximo esperando el cerrojo |

```mermaid
flowchart TD
    A["Arranque"] --> B["Cliente propio,<br/>fuera del pool"]
    B --> C{"pg_try_advisory_lock<br/>clave 73102026"}
    C -- "no" --> D{"Pasaron 60 s"}
    D -- "no" --> E["Pausa de 200 ms"] --> C
    D -- "sí" --> F["Error: otro proceso tiene el cerrojo"]
    C -- "sí" --> G["aplicarEsquema<br/>sql/gestor.sql"]
    G --> H["pg_advisory_unlock<br/>y cerrar el cliente"]
    H --> I["El servidor empieza a escuchar"]
```

**Por qué existe.** La API, el worker y el gestor arrancan a la vez contra la misma base y cada uno aplica su esquema. Sin un cerrojo, dos procesos podrían ejecutar `CREATE ... IF NOT EXISTS` a la vez y chocar. El cerrojo los pone en fila.

**Por qué `pg_try_advisory_lock` con pausas y no `pg_advisory_lock`.** Una sentencia bloqueada esperando el cerrojo mantiene abierta su instantánea, y eso reabriría un interbloqueo con el `CREATE INDEX CONCURRENTLY` del checkpointer (el comentario de `conCerrojoDeArranque` lo explica así). Con el intento sin espera, ninguna sentencia queda bloqueada. El cerrojo vive en una conexión propia, fuera del pool.

Detalles que cubren los tests de `src/db.test.ts`: dos arranques simultáneos no se solapan; si otro proceso retiene el cerrojo más allá del plazo, falla; el cerrojo se libera aunque la tarea falle. Además, en el código, un fallo del `unlock` no tapa el error de la tarea, porque al cerrar el cliente se libera igual (esto no tiene test).

`aplicarEsquema` lee el fichero de la variable `ESQUEMA_SQL` o, si no está, `sql/gestor.sql`, lo ejecuta de una vez y registra entonces el tipo `vector` (en una base nueva la extensión se acaba de crear).

## Una base compartida en local, con sus consecuencias

En local, el gestor usa el Postgres de `expedientes-ia` (servicio `postgres`, `localhost:5433` desde el equipo) y la **misma base** que la API y el worker. De ahí se deduce:

- Este repositorio solo crea lo suyo: las dos extensiones, el esquema `gestor` y sus dos tablas.
- La API y el worker aplican su esquema completo, que incluye también las tablas del gestor, con el mismo `IF NOT EXISTS`, bajo el mismo cerrojo y la misma clave.
- **Si cambia una tabla del esquema `gestor`, hay que cambiarla en los dos repositorios**: en `sql/gestor.sql` de aquí y en `backend/sql/001_esquema.sql` de `expedientes-ia`. Si no, el que se aplique primero gana y el otro no corregirá la tabla (por el `IF NOT EXISTS`).

Un despliegue real debería darle su propia base: es otro sistema, y nadie más que él debería leer ni escribir sus tablas. Hoy no es así ni siquiera en Azure, donde el gestor de Python comparte la conexión con la API y el worker. Ver [ADR 0004](adr/0004-base-compartida-y-cerrojo-de-arranque.md).

## La base de test

Los tests de vitest usan una base real y la vacían, por lo que tienen que tener una barrera para no tocar nunca la base de la demo.

- `src/base-de-test.ts` exporta `comprobarBaseDeTest(databaseUrl)`: lanza si el nombre de la base (la ruta de la URL) **no contiene «test»**. Solo mira el nombre, no el usuario ni el host, y si la URL no es válida lanza un error sin ponerla en el mensaje (llevaría la contraseña). No se compila a `dist/` (está excluida en `tsconfig.json`).
- `pruebas/apoyo-db.ts` define `URL_TEST` (`DATABASE_URL_TEST`, o `postgresql://expedientes:expedientes@localhost:5433/expedientes_test_ts`) y, en `prepararBaseTest`, comprueba el nombre antes de aplicar el esquema, vaciar `gestor.documentos` y `gestor.expedientes` (`TRUNCATE`) y cargar dos expedientes de prueba.
- `pruebas/crear-base-test.ts` crea la base de test si no existe: se conecta a la base `postgres` del mismo servidor, solo crea nombres que contienen «test» y solo hechos de `[a-z0-9_]` (el nombre va dentro del SQL), y **nunca borra nada**. Lo llama `scripts/puerta.sh`; a mano, `npx tsx pruebas/crear-base-test.ts`.
- `vitest.config.ts` ejecuta los ficheros uno tras otro (`fileParallelism: false`), porque comparten una única base.

Cómo se ejecutan los tests y la CI está en [10. Calidad, tests y CI](10-calidad-tests-y-ci.md).

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`sql/gestor.sql`](../sql/gestor.sql) | El esquema: extensiones, esquema `gestor`, `expedientes` con su índice HNSW y `documentos` |
| [`src/dominio/repositorio.ts`](../src/dominio/repositorio.ts) | Las funciones SQL: guardar, obtener, buscar, describir, archivar e insertar expedientes |
| [`src/dominio/repositorio.test.ts`](../src/dominio/repositorio.test.ts) | Los tests del repositorio contra una base real |
| [`src/dominio/modelos.ts`](../src/dominio/modelos.ts) | `TIPOS_DOCUMENTO`, `Candidato` y `MAX_CANDIDATOS` |
| [`src/db.ts`](../src/db.ts) | `crearPool`, `conCerrojoDeArranque` y `aplicarEsquema` |
| [`src/db.test.ts`](../src/db.test.ts) | Los tests del cerrojo y del esquema |
| [`src/arranque.ts`](../src/arranque.ts) | El orden del arranque: ajustes, esquema bajo cerrojo, escucha |
| [`src/base-de-test.ts`](../src/base-de-test.ts) | La comprobación de que la base es de test |
| [`pruebas/crear-base-test.ts`](../pruebas/crear-base-test.ts) | Crea la base de test si no existe |
| [`pruebas/apoyo-db.ts`](../pruebas/apoyo-db.ts) | `URL_TEST` y utilidades de base para los tests |

<!-- navegacion -->

---

[← 6. La bandeja y la extracción del texto](06-bandeja-y-extraccion.md) · [Índice](README.md) · [8. Seguridad →](08-seguridad.md)
