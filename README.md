# expedientes-gestor-ts

El gestor documental de `expedientes-ia`, escrito en Node y TypeScript. Es el «otro sistema» al que la API
y el agente de `expedientes-ia` llaman: recibe los PDF en una bandeja, guarda su texto y los expedientes en
Postgres y expone un servidor MCP con cuatro herramientas, con los permisos decididos aquí a partir del
token de Entra ID de quien llama.

Es una segunda implementación del gestor de Python que vive en `expedientes-ia`
(`backend/src/expedientes/gestor/`), con el mismo contrato. Por eso puede sustituirlo sin cambiar una línea
de la API, del agente ni de la web. Este repositorio es para quien trabaja en el gestor; quien quiere
entender el sistema completo empieza por el README de
[`expedientes-ia`](https://github.com/pedroleni/expedientes-ia).

> **Documentación completa, con diagramas:** [`docs/`](docs/README.md). Explica la arquitectura, el
> funcionamiento paso a paso, el servidor MCP y sus permisos, la validación del token de Entra ID, la bandeja
> y la extracción del PDF, los datos, la seguridad, el desarrollo en local, los tests y la CI, las
> equivalencias con el gestor de Python y las decisiones, con sus ADR.

## El contrato

Los dos repositorios solo se tocan en cuatro puntos:

| Punto de contacto | Qué es |
| --- | --- |
| Herramientas MCP en `/mcp` | `leer_documento`, `buscar_expedientes`, `describir_expedientes` y `archivar_documento`, con transporte Streamable HTTP sin sesión. Mismos nombres, argumentos, salidas (`structuredContent`) y errores (`permiso_denegado`, `documento_no_encontrado`, `ya_archivado_en_otro_expediente`) que el gestor de Python. Ante un fallo inesperado responde `error_interno`, donde Python devuelve su propio texto ([equivalencias](docs/11-equivalencias-con-python.md)). |
| `POST /bandeja` | Multipart con el campo `archivo`. Token delegado con el ámbito `Documentos.Gestionar` (401 si no vale, 403 si falta el ámbito); responde 201 con `{"documento_id": "<uuid>"}`. |
| Token de Entra ID | Token de acceso v2 firmado con RS256, audiencia `GESTOR_CLIENT_ID` y `tid` igual a `ENTRA_TENANT_ID`. El agente llega con un token de aplicación (rol `Documentos.Leer`, `azp` igual a `API_CLIENT_ID`); una persona, con un token OBO (ámbito `Documentos.Gestionar`). |
| Esquema `gestor` de Postgres | Las tablas `gestor.expedientes` y `gestor.documentos` de [`sql/gestor.sql`](sql/gestor.sql). |

Además, `GET /salud` responde `{"estado": "ok"}` sin autenticación y
`/.well-known/oauth-protected-resource/mcp` publica los metadatos del recurso protegido.

La descripción completa (diferencias con Python, validación del token con `jose`, la paridad de los PDF y
la prueba con el cliente de Python) está en el apartado 17 de la documentación de
[`expedientes-ia`](https://github.com/pedroleni/expedientes-ia):
[`docs/17-gestor-en-typescript.md`](https://github.com/pedroleni/expedientes-ia/blob/main/docs/17-gestor-en-typescript.md).
El contrato del gestor de Python, que es la fuente de verdad, está en
[`docs/07-gestor-documental-y-mcp.md`](https://github.com/pedroleni/expedientes-ia/blob/main/docs/07-gestor-documental-y-mcp.md)
del mismo repositorio. Para la prueba con el cliente de Python y para regenerar la paridad, `expedientes-ia`
tiene que estar clonado en la carpeta hermana de esta (`../expedientes-ia`).

> [!IMPORTANT]
> Si algo no cuadra con el cliente de Python, se corrige este servidor, nunca el cliente. Un cambio en el
> contrato hay que hacerlo en los dos repositorios.

## Estructura

| Ruta | Qué contiene |
| --- | --- |
| `src/servidor.ts` | El punto de entrada de producción: llama a `arrancarGestor()`. |
| `src/arranque.ts` | `arrancarGestor`: ajustes, el esquema bajo el cerrojo de arranque, la escucha y la parada ordenada. |
| `src/app.ts` | `crearApp`: rutas, `cabeceraBearerEstricta`, `requireBearerAuth`, protección del transporte y el manejador MCP. |
| `src/bandeja.ts` | `POST /bandeja`. |
| `src/mcp/` | Las cuatro herramientas, sus permisos y el `Llamante`. |
| `src/identidad/validador.ts` | `ValidadorEntra`, `verificarTokenGestor` y `ErrorToken`. |
| `src/dominio/` | El repositorio SQL, los extractores de números de procedimiento y NIF, la extracción de texto con `unpdf` y los embeddings. |
| `src/config.ts` y `src/db.ts` | Los ajustes y la preparación de la base. |
| `src/servidor-pruebas.ts` y `src/base-de-test.ts` | Solo para pruebas y fuera de `dist/`: el arranque con un JWKS falso y un embebedor determinista que usa la prueba de interoperabilidad. |
| `sql/gestor.sql` | El esquema del gestor, idempotente. |
| `pruebas/` | Apoyo de los tests: claves falsas, PDF mínimos, la base de test, los 12 PDF de demostración (`pruebas/pdf/`) y `paridad-pdf.json`. |
| `scripts/puerta.sh` | La puerta de calidad local. |
| `docs/` | La documentación completa: 13 apartados, los cinco ADR (`docs/adr/`) y las normas de código. |
| `docs/clean-code.md` | Las normas de clean code que se aplican a este repositorio. |

## Cómo se arranca

### Dentro de la pila de `expedientes-ia`

Es el uso normal. Desde `expedientes-ia`:

```bash
make arrancar-ts
```

El `docker-compose.ts.yml` de `expedientes-ia` sustituye su servicio `gestor` por una imagen construida con
el `Dockerfile` de este repositorio (`context: ../expedientes-gestor-ts`). Mismo nombre de servicio, mismo
puerto 8001 y la misma URL para la API y el worker. Las dos carpetas tienen que estar una junto a la otra.

### Solo el gestor

```bash
npm ci
npm run build
DATABASE_URL=postgresql://expedientes:expedientes@localhost:5433/expedientes \
  ENTRA_TENANT_ID=... GESTOR_CLIENT_ID=... API_CLIENT_ID=... \
  npm run inicio
```

O con Docker, desde la raíz de este repositorio:

```bash
docker build -t expedientes-gestor-ts .
```

La imagen tiene dos etapas: la primera compila con `tsc`; la segunda instala solo las dependencias de
producción, copia `dist/` y `sql/gestor.sql` (`ESQUEMA_SQL=/app/sql/gestor.sql`) y ejecuta
`node dist/servidor.js` con el usuario `node` en el puerto 8001.

### Lo que hace al arrancar

1. Lee los ajustes (`leerAjustes`) y, con `PROVEEDOR_IA=azure`, se niega a arrancar si hay una clave o un
   token de Azure OpenAI en el entorno (`comprobarConfigAzure`).
2. Aplica `sql/gestor.sql` (o el fichero de `ESQUEMA_SQL`) dentro de un cerrojo consultivo
   (`pg_try_advisory_lock` en bucle con la clave `73102026`, pausas de 0,2 s y un plazo de 60 s).
3. Escucha en `PUERTO` y cierra el servidor y el pool al recibir `SIGTERM` o `SIGINT`.

## La base de datos

En local, el gestor comparte el Postgres de `expedientes-ia` (el servicio `postgres` de su
`docker-compose.yml`, en `localhost:5433`) y la misma base que la API y el worker. Por eso:

- Este repositorio solo crea lo suyo: las extensiones `vector` y `pgcrypto`, el esquema `gestor`,
  `gestor.expedientes` con su índice HNSW y `gestor.documentos`. Es el mismo SQL que la parte del gestor de
  `backend/sql/001_esquema.sql` en `expedientes-ia`, y todo va con `IF NOT EXISTS`.
- La API y el worker aplican su esquema completo (que incluye también estas tablas, con el mismo
  `IF NOT EXISTS`) bajo el mismo cerrojo consultivo y con la misma clave. Así nunca hay dos procesos
  aplicando un esquema a la vez.
- Si cambia una tabla del esquema `gestor`, hay que cambiarla en los dos ficheros.

En producción el gestor tendría su propia base: es otro sistema, y nadie más que él tendría que leer ni
escribir sus tablas.

## Variables de entorno

Son las mismas que usa el gestor de Python, con los mismos valores por defecto.

| Variable | Para qué | Por defecto |
| --- | --- | --- |
| `DATABASE_URL` | La base de Postgres con pgvector. | `postgresql://expedientes:expedientes@localhost:5433/expedientes` |
| `ENTRA_TENANT_ID` | El tenant de Entra ID: emisor y `tid` del token. | vacío |
| `GESTOR_CLIENT_ID` | La audiencia que tienen que traer los tokens. | vacío |
| `API_CLIENT_ID` | El único `azp` admitido en un token de aplicación. | vacío |
| `GESTOR_HOSTS_PERMITIDOS` | Las cabeceras `Host` admitidas en `/mcp`, separadas por comas (421 si no coincide). | `gestor:8001,localhost:8001,127.0.0.1:8001` |
| `GESTOR_URL_RECURSO` | El recurso que se anuncia en los metadatos del recurso protegido. | `http://gestor:8001/mcp` |
| `PROVEEDOR_IA` | `ollama` o `azure`, para los embeddings de la consulta. | `ollama` |
| `OLLAMA_URL` | La URL de Ollama. | `http://localhost:11434` |
| `MODELO_EMBEDDINGS` | El modelo de embeddings de Ollama. | `nomic-embed-text` |
| `AZURE_OPENAI_ENDPOINT`, `AZURE_OPENAI_API_VERSION`, `AZURE_OPENAI_DESPLIEGUE_EMBEDDINGS` | Azure OpenAI, sin clave. | vacío, `2024-10-21`, vacío |
| `AZURE_CLIENT_ID_IDENTIDAD` | La identidad gestionada con la que se piden los embeddings a Azure. | vacío |
| `PUERTO` | El puerto de escucha. | `8001` |
| `ESQUEMA_SQL` | El fichero de esquema que se aplica al arrancar. | `sql/gestor.sql` |

Solo para pruebas: `DATABASE_URL_TEST` (la base de los tests; por defecto, `expedientes_test_ts` en
`localhost:5433`) y `JWKS_PRUEBAS` (el JWKS falso de `servidor-pruebas.ts`).

## Cómo se prueba

```bash
npm run puerta
```

`scripts/puerta.sh` hace `npm ci` si falta `node_modules`, crea la base de test si no existe
(`pruebas/crear-base-test.ts`, solo si su nombre contiene «test») y ejecuta, en este orden,
`npm run typecheck`, `npm run lint`, `npx vitest run` y `npm run build`. Necesita el Postgres de
`expedientes-ia` en marcha (o cualquier Postgres con pgvector en `DATABASE_URL_TEST`).

Los tests de vitest usan una base real y la vacían; antes de tocar nada comprueban que su nombre contiene
«test», así que nunca pueden borrar la base de la demo. Cubren la validación del token, la matriz de
permisos de las herramientas, la bandeja, el repositorio, la configuración, los extractores, los
embeddings y la paridad del PDF. Muchos `it` llevan el nombre del test de Python que portan; las rutas
`backend/...` que aparecen en los comentarios son de `expedientes-ia`.

La CI (`.github/workflows/ci.yml`) hace lo mismo que la puerta, con un servicio `pgvector/pgvector:pg17`.

### La paridad del PDF

Los extractores tienen que dar los mismos números de procedimiento y NIF que el gestor de Python para los
12 PDF de demostración, y la extracción del texto, el mismo texto salvo espacios.
`src/dominio/texto.test.ts` compara lo que extrae `unpdf` de `pruebas/pdf/` con
`pruebas/paridad-pdf.json`, una fotografía de lo que extrae Python.

Los PDF de `pruebas/pdf/` son copia de `backend/datos/pdf/` de `expedientes-ia`. Si cambian esos PDF o el
extractor de Python, se vuelven a copiar y se regenera el JSON desde `expedientes-ia`, con el entorno de su
backend:

```bash
cd ../expedientes-ia/backend
uv run python pruebas_interop/generar_paridad.py
```

El script escribe en `../expedientes-gestor-ts/pruebas/paridad-pdf.json` (o en la ruta que se le pase como
argumento).

### La prueba con el cliente de Python

La prueba de interoperabilidad vive en `expedientes-ia`, porque usa su cliente MCP real
(`ClienteGestorMCP`). Arranca `src/servidor-pruebas.ts` de este repositorio con `npx tsx`, carga datos con
el repositorio de Python y hace 13 comprobaciones: las cuatro herramientas, las denegaciones y una subida a
`POST /bandeja` como la de la API. Se ejecuta desde `expedientes-ia` con `make tests-ts`, con `npm ci` hecho
aquí. No entra en ninguna de las dos puertas.

## Normas de código

Las normas de clean code que se aplican a este repositorio están en
[`docs/clean-code.md`](docs/clean-code.md). Son las de TypeScript, seguridad y tests de `expedientes-ia`
que no son de React.
