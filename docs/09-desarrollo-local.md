# 9. Desarrollo en local

Este apartado dice qué hace falta para trabajar con el gestor en tu máquina, las tres maneras de arrancarlo, todas las variables de entorno con su valor por defecto, los scripts de `package.json` y los problemas más frecuentes y su causa. Es para quien vaya a desarrollar o probar el gestor. La forma de la pila completa está en [2. Arquitectura](02-arquitectura.md); cómo se prueba y qué hace la CI, en [10. Calidad, tests y CI](10-calidad-tests-y-ci.md).

## Requisitos

| Requisito | Para qué |
| --- | --- |
| Node 22 o superior | Lo exige `engines` de `package.json`; el `Dockerfile` usa `node:22-alpine` |
| Docker | Para el Postgres de `expedientes-ia` y para arrancar el gestor dentro de la pila |
| El Postgres de `expedientes-ia` en el puerto 5433 | Es la base por defecto (`DATABASE_URL`) y la de los tests. Imagen `pgvector/pgvector:pg17`; se levanta con el `docker-compose.yml` de `expedientes-ia` |
| Ollama con `nomic-embed-text` | Solo si vas a usar `buscar_expedientes` en local con `PROVEEDOR_IA=ollama`. Subir PDF a la bandeja no lo necesita |
| `expedientes-ia` clonado en la carpeta hermana | Para `make arrancar-ts` y para regenerar la paridad de los PDF |

## Los tres modos de arranque

### Dentro de la pila de `expedientes-ia`

Es el uso normal. Desde `expedientes-ia`:

```bash
make arrancar-ts
```

Ejecuta `docker compose -f docker-compose.yml -f docker-compose.ts.yml up -d --build`. El segundo fichero sustituye la construcción del servicio `gestor`: en lugar de la imagen de Python, construye la de este repositorio (`context: ../expedientes-gestor-ts`, con su `Dockerfile`) y arranca con `node dist/servidor.js`. Lo demás del servicio (nombre, puerto 8001, `env_file: .env`, dependencia del Postgres) viene del `docker-compose.yml` de `expedientes-ia`. Se para con `make parar`. Las dos carpetas tienen que estar una junto a la otra.

### Solo el gestor, con Node

Con el Postgres de `expedientes-ia` en marcha:

```bash
npm ci
npm run build
DATABASE_URL=postgresql://expedientes:expedientes@localhost:5433/expedientes \
  ENTRA_TENANT_ID=... GESTOR_CLIENT_ID=... API_CLIENT_ID=... \
  npm run inicio
```

`npm run inicio` ejecuta `node dist/servidor.js`, así que hay que compilar antes con `npm run build`. Escucha en `PUERTO` (8001 por defecto).

### Con Docker

Desde la raíz de este repositorio:

```bash
docker build -t expedientes-gestor-ts .
```

El `Dockerfile` tiene dos etapas:

| Etapa | Qué hace |
| --- | --- |
| `compilacion` | `npm ci` con todas las dependencias, copia `tsconfig.json` y `src` y ejecuta `npm run build` |
| `ejecucion` | `NODE_ENV=production` y `ESQUEMA_SQL=/app/sql/gestor.sql`; `npm ci --omit=dev`; copia `dist/` de la etapa anterior y `sql/gestor.sql`; ejecuta como el usuario `node`; expone el 8001 y lanza `node dist/servidor.js` |

La imagen final no lleva las dependencias de desarrollo, ni los tests, ni `pruebas/` (el `.dockerignore` lo excluye), ni `src/servidor-pruebas.ts` ni `src/base-de-test.ts`, que están fuera de la compilación.

## Cómo encaja en la pila local

```mermaid
flowchart LR
    Web["web<br/>localhost:5173"] --> API["api<br/>localhost:8010"]
    API -- "POST /bandeja<br/>MCP en /mcp" --> G["gestor TypeScript<br/>gestor:8001"]
    W["worker"] -- "MCP en /mcp" --> G
    API --> PG[("postgres<br/>pgvector<br/>localhost:5433")]
    W --> PG
    G --> PG
    G -- "embeddings de la consulta" --> O["Ollama del equipo<br/>host.docker.internal:11434"]
    G -. "con PROVEEDOR_IA=azure" .-> AZ["Azure OpenAI<br/>token de Entra ID"]
```

El `docker-compose.yml` de `expedientes-ia` define `postgres`, `gestor`, `api`, `worker` y `web`. Con `make arrancar-ts` solo cambia el `gestor`.

| Servicio | Dónde | Notas |
| --- | --- | --- |
| `postgres` | `127.0.0.1:5433` en el equipo; `postgres:5432` dentro de la red de Docker | Usuario, contraseña y base `expedientes`. Comparte base con el gestor |
| `gestor` | `127.0.0.1:8001` en el equipo; `gestor:8001` dentro de la red | Este repositorio, o el gestor de Python con `make arrancar` |
| `api` | `127.0.0.1:8010` | Sube los PDF a `POST /bandeja` |
| `worker` | Sin puerto | Habla con el gestor por MCP |
| `web` | `127.0.0.1:5173` | El frontend |
| Ollama | `11434` en el equipo, visto desde Docker como `host.docker.internal` | No lo levanta el compose; `OLLAMA_URL` del `.env` de `expedientes-ia` apunta a él |

> [!NOTE]
> El gestor de TypeScript y el de Python son intercambiables: mismo nombre de servicio, mismo puerto y misma URL. Cambia solo el comando con el que se arranca la pila.

## Variables de entorno

Las trece primeras salen de `leerAjustes` en `src/config.ts`, con los mismos nombres y valores por defecto que en el gestor de Python. `PUERTO` y `ESQUEMA_SQL` son solo de este gestor (el de Python recibe el puerto en el comando de uvicorn).

| Variable | Para qué | Por defecto |
| --- | --- | --- |
| `DATABASE_URL` | La base de Postgres con pgvector | `postgresql://expedientes:expedientes@localhost:5433/expedientes` |
| `ENTRA_TENANT_ID` | El tenant de Entra ID: de él salen el emisor y el `tid` que se comprueban en el token | vacío |
| `GESTOR_CLIENT_ID` | La audiencia que tienen que traer los tokens | vacío |
| `API_CLIENT_ID` | El único `azp` admitido en un token de aplicación | vacío |
| `GESTOR_HOSTS_PERMITIDOS` | Las cabeceras `Host` admitidas en `/mcp`, separadas por comas | `gestor:8001,localhost:8001,127.0.0.1:8001` |
| `GESTOR_URL_RECURSO` | El recurso que se anuncia en los metadatos del recurso protegido | `http://gestor:8001/mcp` |
| `PROVEEDOR_IA` | `ollama` o `azure`; cualquier otro valor impide arrancar | `ollama` |
| `OLLAMA_URL` | La URL de Ollama | `http://localhost:11434` |
| `MODELO_EMBEDDINGS` | El modelo de embeddings de Ollama | `nomic-embed-text` |
| `AZURE_OPENAI_ENDPOINT` | El endpoint de Azure OpenAI | vacío |
| `AZURE_OPENAI_API_VERSION` | La versión de la API de Azure OpenAI | `2024-10-21` |
| `AZURE_OPENAI_DESPLIEGUE_EMBEDDINGS` | El despliegue de embeddings en Azure OpenAI | vacío |
| `AZURE_CLIENT_ID_IDENTIDAD` | La identidad gestionada con la que se piden los embeddings; vacío usa `DefaultAzureCredential` | vacío |
| `PUERTO` | El puerto de escucha (se lee en `src/arranque.ts`) | `8001` |
| `ESQUEMA_SQL` | El fichero de esquema que se aplica al arrancar (se lee en `src/db.ts`) | `sql/gestor.sql` |

Solo para pruebas: `DATABASE_URL_TEST` (la base de los tests; por defecto `postgresql://expedientes:expedientes@localhost:5433/expedientes_test_ts`) y `JWKS_PRUEBAS` (la ruta del JWKS falso que lee `src/servidor-pruebas.ts`).

> [!WARNING]
> Con `PROVEEDOR_IA=azure` no puede haber `AZURE_OPENAI_API_KEY` ni `AZURE_OPENAI_AD_TOKEN` en el entorno: el gestor se niega a arrancar. Solo se usa Entra ID.

En la pila de `expedientes-ia` el gestor recibe estas variables por el `.env` de ese repositorio (`env_file: .env`); el `.env.example` de allí es la plantilla. Un valor vacío en el `.env` cuenta como vacío, no como «sin definir»: no activa el valor por defecto de aquí, porque solo se usa el valor por defecto cuando la variable no existe.

## Los scripts de `package.json`

| Script | Qué ejecuta | Para qué |
| --- | --- | --- |
| `npm run build` | `tsc -p .` | Compila `src/` a `dist/` |
| `npm run typecheck` | `tsc --noEmit -p . && tsc --noEmit -p tsconfig.pruebas.json` | Comprueba los tipos del código y de las pruebas, sin generar nada |
| `npm run lint` | `eslint .` | El lint |
| `npm test` | `vitest run` | Los tests; necesitan el Postgres con pgvector (ver abajo) |
| `npm run inicio` | `node dist/servidor.js` | Arranca el gestor ya compilado |
| `npm run puerta` | `bash scripts/puerta.sh` | La puerta de calidad local: crea la base de test si falta y ejecuta typecheck, lint, tests y build |

Los tests y la puerta usan la base `expedientes_test_ts` del mismo servidor (`localhost:5433`), no la base de la demo; ver [7. Datos y persistencia](07-datos-y-persistencia.md#la-base-de-test).

## Problemas frecuentes

| Síntoma | Causa | Qué hacer |
| --- | --- | --- |
| `Otro proceso tiene el cerrojo de arranque de la base desde hace más de 60 s` y el gestor sale con código 1 | Otro proceso (API, worker u otro gestor) retiene el cerrojo consultivo de arranque (`73102026`) más allá del plazo de 60 s | Mira qué proceso tiene una sesión abierta en Postgres y espera a que acabe su arranque; reinicia el que esté colgado. El cerrojo se libera al cerrar la conexión |
| Todas las llamadas con token dan 401 | Falta `ENTRA_TENANT_ID` o `GESTOR_CLIENT_ID`. Con valores vacíos el gestor arranca, pero el validador rechaza todos los tokens (motivo `configuracion`, con un aviso en el log). Si solo falta `API_CLIENT_ID`, el 401 es solo para los tokens de aplicación del agente en `/mcp` | Rellénalas (en la pila, las genera `scripts/entra-crear.sh` de `expedientes-ia` en su `.env`) |
| `/mcp` responde 421 `Invalid Host header` | El `Host` de la petición no está en `GESTOR_HOSTS_PERMITIDOS` | Añade el host y puerto con los que llamas (por ejemplo, `localhost:8001`); `:*` admite cualquier puerto de un host |
| `/mcp` responde 403 `Invalid Origin header` | La petición trae cabecera `Origin`: no se admite ningún origen | Llama desde el servidor, no desde un navegador |
| `No se ha podido arrancar el gestor: Con PROVEEDOR_IA=azure no debe haber ... en el entorno` | Hay `AZURE_OPENAI_API_KEY` o `AZURE_OPENAI_AD_TOKEN` en el entorno | Quita esas variables: con Azure solo se usa Entra ID (la identidad gestionada de `AZURE_CLIENT_ID_IDENTIDAD` o `DefaultAzureCredential`) |
| `PROVEEDOR_IA debe ser «ollama» o «azure»` | Valor no válido en la variable | Corrige el valor |
| `Falta configuración de Azure OpenAI: azureOpenaiEndpoint, ...` | Con `azure`, falta `AZURE_OPENAI_ENDPOINT` o `AZURE_OPENAI_DESPLIEGUE_EMBEDDINGS`; el embebedor se crea al construir la app | Define las dos |
| `buscar_expedientes` falla pero la bandeja funciona | Ollama no está en marcha o no tiene el modelo: el embebedor solo se llama al buscar | Arranca Ollama y haz `ollama pull nomic-embed-text`; desde Docker, comprueba `OLLAMA_URL` |
| `bandeja` responde 411 | La petición no trae `Content-Length` (por ejemplo, con `Transfer-Encoding: chunked`) | Envía el cuerpo con longitud |
| Los tests no encuentran Postgres | No está levantado el servicio `postgres` de `expedientes-ia` en `localhost:5433` | `docker compose up -d --wait postgres` en `expedientes-ia` |
| `solo se trabaja contra una base de test` | `DATABASE_URL_TEST` (o `DATABASE_URL`, con `src/servidor-pruebas.ts`) apunta a una base cuyo nombre no contiene «test» | Usa una base de test; es la barrera que protege la demo |
| `No se ha podido escuchar en el puerto` | El 8001 está ocupado, por ejemplo por el gestor de Python de la pila | `make parar` o cambia `PUERTO` |

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`package.json`](../package.json) | Los scripts, las dependencias y `engines` (Node 22) |
| [`Dockerfile`](../Dockerfile) | La imagen de dos etapas |
| [`src/config.ts`](../src/config.ts) | `leerAjustes`, los valores por defecto y `comprobarConfigAzure` |
| [`src/arranque.ts`](../src/arranque.ts) | El arranque, `PUERTO` y la parada con `SIGTERM` y `SIGINT` |
| [`src/servidor.ts`](../src/servidor.ts) | El punto de entrada de producción |
| [`src/servidor-pruebas.ts`](../src/servidor-pruebas.ts) | El arranque solo para pruebas, con JWKS falso |
| [`scripts/puerta.sh`](../scripts/puerta.sh) | La puerta de calidad local |
| [`sql/gestor.sql`](../sql/gestor.sql) | El esquema que se aplica al arrancar |

<!-- navegacion -->

---

[← 8. Seguridad](08-seguridad.md) · [Índice](README.md) · [10. Calidad, tests y CI →](10-calidad-tests-y-ci.md)
