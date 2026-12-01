# 1. Visión general

Este apartado explica qué es `expedientes-gestor-ts`, por qué existe y qué hace y qué no hace. Es para quien llega
al repositorio por primera vez y quiere saber, antes de leer código, dónde encaja esta pieza y cuál es su
contrato con el resto del sistema. El detalle de cada parte está en los apartados siguientes y se enlaza desde aquí.

## Qué es el gestor y por qué es «el otro sistema»

`expedientes-gestor-ts` es un gestor documental escrito en Node y TypeScript. Recibe PDF en una bandeja, guarda el
PDF y su texto en Postgres, lee de allí los expedientes y expone un servidor MCP con cuatro herramientas para leer,
buscar, describir y archivar. Es un único servicio: un proceso de Express que atiende `GET /salud`, `POST /bandeja`
y `/mcp`.

Es una segunda implementación del gestor de Python que vive en
[`expedientes-ia`](https://github.com/pedroleni/expedientes-ia), con el mismo contrato. La API y el agente de
`expedientes-ia` lo tratan como «otro sistema»: no comparten código con él, solo le hacen llamadas. Tiene su
propio lenguaje, sus dependencias, su imagen, su puerta de calidad y su CI. Por eso puede ponerse en el lugar del
gestor de Python sin cambiar una línea de la API, del agente ni de la web.

Esa separación es la que da sentido al gestor: es la frontera de confianza. Los permisos no los decide el agente
ni la API, los decide el gestor con el token de cada llamada.

```mermaid
flowchart LR
    subgraph ia["expedientes-ia"]
        api["API"]
        agente["Agente<br/>cliente MCP"]
    end
    subgraph gestor["expedientes-gestor-ts"]
        srv["Gestor<br/>Express, un solo servicio"]
    end
    api -->|"POST /bandeja<br/>token OBO"| srv
    api -->|"/mcp<br/>token OBO"| srv
    agente -->|"/mcp<br/>token de aplicación"| srv
    srv --> bd[("Postgres<br/>esquema gestor")]
```

## El contrato en cuatro puntos

Los dos repositorios solo se tocan en cuatro puntos. Aquí van resumidos; el detalle está en los apartados
indicados.

| Punto de contacto | Qué es | Detalle |
| --- | --- | --- |
| Herramientas MCP en `/mcp` | `leer_documento`, `buscar_expedientes`, `describir_expedientes` y `archivar_documento`, con transporte Streamable HTTP sin sesión. Mismos nombres, argumentos, salidas y errores (`permiso_denegado`, `documento_no_encontrado`, `ya_archivado_en_otro_expediente`) que el gestor de Python. | [4. El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md) |
| Token de Entra ID | Token de acceso v2 con audiencia `GESTOR_CLIENT_ID`. El agente llega con un token de aplicación (rol `Documentos.Leer`); una persona, con un token OBO (ámbito `Documentos.Gestionar`). | [5. Identidad: el token de Entra ID](05-identidad-y-token.md) |
| `POST /bandeja` | Multipart con el campo `archivo`. Responde 201 con `{"documento_id": "<uuid>"}`; 401 si el token no vale y 403 si falta el ámbito. | [6. La bandeja y la extracción del texto](06-bandeja-y-extraccion.md) |
| Esquema `gestor` de Postgres | Las tablas `gestor.expedientes` y `gestor.documentos` de [`sql/gestor.sql`](../sql/gestor.sql). | [7. Datos y persistencia](07-datos-y-persistencia.md) |

Además, `GET /salud` responde `{"estado": "ok"}` sin autenticación y `/.well-known/oauth-protected-resource/mcp`
publica los metadatos del recurso protegido.

> [!IMPORTANT]
> Si algo no cuadra con el cliente de Python, se corrige este servidor, nunca el cliente. Un cambio en el
> contrato hay que hacerlo en los dos repositorios. Las diferencias que sí existen están en
> [11. Equivalencias con el gestor de Python](11-equivalencias-con-python.md).

## Qué hace y qué no hace

| Hace | No hace |
| --- | --- |
| Valida el token de Entra ID en cada llamada y deduce de él quién llama. | No usa ningún modelo de lenguaje para decidir nada. |
| Aplica permisos por grupo a partir de ese token. | No se fía de nada que diga quien llama: ni de los grupos ni de la identidad en los argumentos. |
| Extrae el texto de los PDF y saca de él los números de procedimiento y los NIF. | No clasifica ni interpreta el documento: eso es del agente. |
| Calcula el embedding de la consulta de búsqueda y busca en Postgres: primero las coincidencias exactas por número o NIF y después por similitud coseno. | No calcula embeddings de los expedientes ni de los documentos: solo de la consulta. |
| Guarda el PDF y su texto, y archiva un documento en un expediente cuando una persona lo pide. | No decide nada por su cuenta: no archiva, no mueve ni borra por iniciativa propia. |

El gestor es determinista en lo que decide: con los mismos datos y el mismo token, concede o deniega lo mismo y
saca del texto lo mismo. El único componente de
inteligencia artificial que toca es el modelo de embeddings (Ollama o Azure OpenAI), y solo para convertir la
consulta de búsqueda en un vector de 768 dimensiones. El agente, que sí usa modelos, queda fuera de este
repositorio.

## Un laboratorio con datos ficticios

Este repositorio es un laboratorio. Los expedientes, las personas, los grupos y los 12 PDF de demostración de
`pruebas/pdf/` son ficticios, y los identificadores de los tests también. No hay datos reales ni se pretende que
los haya. El objetivo es comprobar que el contrato del gestor es independiente del lenguaje y ejercitar un diseño
de permisos basado en el token.

## Cuándo se usa

La implementación de Python es la que se arranca por defecto en `expedientes-ia`. La de TypeScript es una
alternativa que se activa desde ese repositorio con:

```bash
make arrancar-ts
```

Eso sustituye el servicio `gestor` de la pila por una imagen construida con el `Dockerfile` de este repositorio.
Mismo nombre de servicio, mismo puerto 8001 y misma URL para la API y el worker. Cómo se arranca y se prueba
está en [9. Desarrollo en local](09-desarrollo-local.md).

## El stack

Las versiones son las de [`package.json`](../package.json): un número con `^` admite versiones posteriores
compatibles dentro de la misma versión mayor.

| Librería | Versión | Para qué se usa |
| --- | --- | --- |
| Node | `>=22` (campo `engines`) | El entorno de ejecución. La imagen usa `node:22-alpine`. |
| TypeScript | `^5.9.3` | El lenguaje; se compila con `tsc` a `dist/`. |
| `express` | `^5.3.0` | El servidor HTTP: `/salud`, `/bandeja`, los metadatos y `/mcp`. |
| `@modelcontextprotocol/sdk` | `^1.32.2` | El servidor MCP (`McpServer`), el transporte Streamable HTTP, el middleware `requireBearerAuth` y los metadatos del recurso protegido. |
| `jose` | `^6.2.19` | Verifica la firma del JWT con las claves públicas de Entra ID. |
| `multer` | `^2.5.0` | Lee el formulario multipart de `POST /bandeja`, con un límite de 10 MB. |
| `pg` | `^8.23.1` | La conexión a Postgres. |
| `pgvector` | `^0.3.1` | El tipo `vector` para la búsqueda por similitud. |
| `unpdf` | `^2.2.3` | La extracción del texto de los PDF. |
| `zod` | `^4.6.7` | Los esquemas de entrada y de salida de las herramientas MCP. |
| `@azure/identity` | `^4.14.1` | La credencial de Entra ID para pedir embeddings a Azure OpenAI sin clave. |
| `vitest` | `^5.1.2` | Las pruebas, contra una base de datos real. |
| `supertest` | `^7.3.2` | Las peticiones HTTP de los tests. |
| `eslint` y `typescript-eslint` | `^9.39.5` y `^8.74.0` | El lint, con las reglas recomendadas con comprobación de tipos. |
| `tsx` | `^4.23.15` | Ejecuta TypeScript sin compilar: el servidor de pruebas de la prueba de interoperabilidad y `pruebas/crear-base-test.ts` en la puerta. |

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`../package.json`](../package.json) | Dependencias, versiones, `engines` y scripts (`build`, `typecheck`, `lint`, `test`, `inicio`, `puerta`). |
| [`../src/app.ts`](../src/app.ts) | `crearApp`: las rutas del servicio. |
| [`../src/mcp/servidor-mcp.ts`](../src/mcp/servidor-mcp.ts) | Las cuatro herramientas y sus permisos. |
| [`../src/bandeja.ts`](../src/bandeja.ts) | `POST /bandeja`. |
| [`../sql/gestor.sql`](../sql/gestor.sql) | El esquema `gestor`. |
| [`../Dockerfile`](../Dockerfile) | La imagen en dos etapas. |

<!-- navegacion -->

---

[Índice](README.md) · [2. Arquitectura →](02-arquitectura.md)
