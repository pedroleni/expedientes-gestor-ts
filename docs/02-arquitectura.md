# 2. Arquitectura

Este apartado describe cómo está montado el gestor por dentro: los módulos de `src/`, de qué dependen, cómo
recorre una petición HTTP el camino hasta el repositorio SQL, quién lo llama y con qué identidad, dónde corre y
cómo está organizado el repositorio. Es para quien va a leer o modificar el código.

## Los módulos y cómo dependen entre sí

El gestor es un solo proceso. `app.ts` monta las rutas; de él cuelgan la bandeja y el servidor MCP, que a su vez
usan el repositorio. El validador del token lo usan la bandeja y, para `/mcp`, el propio `app.ts`. Nada del dominio
conoce Express ni el token: solo recibe valores ya validados.

```mermaid
flowchart TD
    servidor["servidor.ts"] --> arranque["arranque.ts"]
    pruebas["servidor-pruebas.ts<br/>solo pruebas"] --> arranque
    arranque --> config["config.ts<br/>ajustes"]
    arranque --> db["db.ts<br/>pool, cerrojo, esquema"]
    arranque --> app["app.ts<br/>crearApp"]
    app --> bandeja["bandeja.ts<br/>POST /bandeja"]
    app --> mcp["mcp/servidor-mcp.ts<br/>cuatro herramientas"]
    app --> validador["identidad/validador.ts<br/>ValidadorEntra"]
    app --> llamante["mcp/llamante.ts<br/>Llamante"]
    app --> embeddings["dominio/embeddings.ts"]
    bandeja --> validador
    bandeja --> texto["dominio/texto.ts<br/>unpdf"]
    bandeja --> repo["dominio/repositorio.ts<br/>SQL"]
    mcp --> llamante
    mcp --> repo
    mcp --> embeddings
    repo --> extractores["dominio/extractores.ts<br/>procedimientos y NIF"]
    repo --> modelos["dominio/modelos.ts"]
    repo --> bd[("Postgres")]
    db --> bd
```

| Módulo | Responsabilidad |
| --- | --- |
| `app.ts` | `crearApp`: monta rutas y middleware, sin abrir conexiones. Contiene `cabeceraBearerEstricta`, el verificador que une el SDK con `verificarTokenGestor`, la protección del transporte y `errorInesperado`. |
| `bandeja.ts` | `POST /bandeja`: valida el token con el ámbito, lee el multipart, extrae el texto y guarda el documento. |
| `mcp/servidor-mcp.ts` | Las cuatro herramientas. Cada una decide con el `Llamante`. |
| `mcp/llamante.ts` | `Llamante`: quién llama, construido solo desde la identidad validada. |
| `identidad/validador.ts` | `ValidadorEntra` y `verificarTokenGestor`: la validación del token. |
| `dominio/repositorio.ts` | Todo el SQL de negocio: guardar, obtener, buscar, describir y archivar (y `insertarExpediente`, que solo usan los tests). No comprueba permisos de quien llama. |
| `dominio/texto.ts`, `extractores.ts`, `embeddings.ts`, `modelos.ts` | Extracción del texto, números de procedimiento y NIF, embeddings de la consulta y tipos. |
| `config.ts`, `db.ts`, `registro.ts` | Los ajustes del entorno, el pool y el cerrojo de arranque, y el log de una línea por suceso. |

## De la petición HTTP al repositorio SQL

Cada ruta recorre capas distintas, pero siempre en el mismo orden: primero se sabe quién llama y después se toca
la base.

```mermaid
flowchart LR
    subgraph bandejaR["POST /bandeja"]
        b1["Token y ámbito<br/>identidadConAmbito"] --> b2["multer<br/>archivo"] --> b3["extraerTexto"] --> b4["guardarDocumento"]
    end
    subgraph mcpR["/mcp"]
        m1["cabeceraBearerEstricta"] --> m2["requireBearerAuth<br/>verificarTokenGestor"] --> m3["Host y Origin"] --> m4["Servidor y transporte<br/>nuevos"] --> m5["Herramienta<br/>con el Llamante"] --> m6["Repositorio"]
    end
    b4 --> bd[("Postgres")]
    m6 --> bd
```

- En `POST /bandeja` el token se valida antes de leer el cuerpo.
- En `/mcp` el orden es: forma de la cabecera, token (401) y, después, `Host` y `Origin` (421 y 403). Un `Host`
  no permitido solo se descubre con un token válido.
- El repositorio no comprueba permisos de quien llama: `describirExpedientes` recibe los grupos ya decididos por la
  herramienta y `buscarExpedientes` filtra por los grupos guardados con el documento.

## `servidor.ts`, `servidor-pruebas.ts` y `arranque.ts`

`arranque.ts` exporta `arrancarGestor(sustitutos)`: lee los ajustes, aplica el esquema bajo el cerrojo, escucha y
se para con `SIGTERM` o `SIGINT`. Los dos puntos de entrada lo comparten y solo difieren en lo que le pasan.

| Fichero | Para qué | Qué le pasa a `arrancarGestor` |
| --- | --- | --- |
| `servidor.ts` | Producción. Es lo que ejecuta `node dist/servidor.js`. | Nada: valida con el JWKS de Entra y embebe con el proveedor configurado. |
| `servidor-pruebas.ts` | Solo pruebas, con `npx tsx`. Lo usa la prueba de interoperabilidad de `expedientes-ia`. | Un `ValidadorEntra` con un JWKS falso leído de `JWKS_PRUEBAS` y un embebedor determinista (siempre el eje 1 de 768 dimensiones). |

`servidor-pruebas.ts` y `base-de-test.ts` están excluidos de `tsconfig.json`: no se compilan a `dist/` y no llegan
a la imagen de Docker. Además, `servidor-pruebas.ts` se niega a arrancar con `NODE_ENV=production` y solo trabaja
contra una base cuyo nombre contiene «test» (`comprobarBaseDeTest`).

## Quién llama a qué y con qué identidad

El gestor solo tiene dos tipos de cliente, y cada uno lleva su token. Esto sale de cómo llama `expedientes-ia`
(ver [su apartado 7](https://github.com/pedroleni/expedientes-ia/blob/main/docs/07-gestor-documental-y-mcp.md))
y de cómo decide aquí el `Llamante`.

| Llamada | La hace | Token | Tipo de llamante |
| --- | --- | --- | --- |
| `leer_documento`, `buscar_expedientes`, `describir_expedientes` | El worker del agente. | De aplicación de la API (rol `Documentos.Leer`). | Agente |
| `leer_documento`, `describir_expedientes` | La API, para enseñar un documento a una persona. | OBO de la persona (ámbito `Documentos.Gestionar`). | Persona |
| `archivar_documento` | La API, dentro del paso de archivar. | OBO de la persona. | Persona |
| `POST /bandeja` | La API, al subir el PDF. | OBO de quien sube. | Persona (solo se exige el ámbito) |

`buscar_expedientes` solo la puede hacer el agente; `archivar_documento`, solo una persona. La web nunca llega al
gestor. Cómo se valida cada token está en [5. Identidad: el token de Entra ID](05-identidad-y-token.md) y cómo
decide cada herramienta, en [4. El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md).

## Dónde corre

- **En local**, dentro de la pila de `expedientes-ia`. `make arrancar-ts` usa
  [`docker-compose.ts.yml`](https://github.com/pedroleni/expedientes-ia/blob/main/docker-compose.ts.yml), que solo
  sustituye el servicio `gestor`: construye la imagen con el `Dockerfile` de este repositorio
  (`context: ../expedientes-gestor-ts`) y ejecuta `node dist/servidor.js`. El resto de servicios no cambia. El
  gestor comparte el Postgres y la base con la API y el worker.
- **En Azure, no.** La infraestructura de `expedientes-ia` (`infra/main.bicep`) despliega el gestor de Python: el
  Container App `ca-gestor` arranca `expedientes.gestor.app:app` con uvicorn en el puerto 8001. No hay ningún
  módulo que construya o despliegue este repositorio. El gestor de TypeScript es una alternativa para local y
  para las pruebas.

> [!NOTE]
> Esto es lo que dicen hoy `infra/` y `docker-compose.ts.yml` de `expedientes-ia`. Si algún día se despliega aquí,
> el `Dockerfile` ya está preparado (usuario `node`, puerto 8001, `ESQUEMA_SQL`), pero faltaría el módulo de
> despliegue. Más en [12. Decisiones, limitaciones y siguientes pasos](12-decisiones-y-limitaciones.md).

## La estructura del repositorio

```text
expedientes-gestor-ts/
├── src/                        El código del gestor
│   ├── servidor.ts             Punto de entrada de producción
│   ├── arranque.ts             arrancarGestor: ajustes, esquema bajo cerrojo, escucha, parada
│   ├── app.ts                  crearApp: rutas, middleware y manejo de errores
│   ├── bandeja.ts              POST /bandeja
│   ├── config.ts               Ajustes leídos del entorno
│   ├── db.ts                   Pool, cerrojo de arranque y esquema
│   ├── registro.ts             Log de una línea por suceso
│   ├── servidor-pruebas.ts     Arranque solo para pruebas (fuera de dist/)
│   ├── base-de-test.ts         Comprueba que la base sea de test (fuera de dist/)
│   ├── mcp/                    Servidor MCP y Llamante
│   ├── identidad/              ValidadorEntra y verificarTokenGestor
│   ├── dominio/                Repositorio SQL, texto, extractores, embeddings y modelos
│   └── **/*.test.ts            Los tests, junto al código que prueban
├── sql/gestor.sql              Esquema gestor, idempotente
├── pruebas/                    Apoyo de los tests
│   ├── apoyo-db.ts             Base de test, grupos y expedientes ficticios
│   ├── apoyo-gestor.ts         Datos ficticios, tokens de prueba y cliente MCP
│   ├── claves.ts               Clave RSA de prueba y tokens con claims de Entra ID
│   ├── crear-base-test.ts      Crea la base de test si no existe
│   ├── pdf.ts                  PDF mínimos para los tests
│   ├── pdf/                    Los 12 PDF de demostración
│   └── paridad-pdf.json        Lo que extrajo el gestor de Python de esos PDF
├── scripts/puerta.sh           La puerta de calidad local
├── docs/                       Esta documentación (y clean-code.md)
├── .github/workflows/ci.yml    La CI
├── Dockerfile                  Imagen en dos etapas
├── package.json                Dependencias y scripts
├── tsconfig.json               Compilación de producción
├── tsconfig.pruebas.json       Tipos de tests y pruebas
├── vitest.config.ts            Configuración de vitest
└── eslint.config.js            Configuración de ESLint
```

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`../src/app.ts`](../src/app.ts) | `crearApp` y las capas de `/mcp`. |
| [`../src/arranque.ts`](../src/arranque.ts) | `arrancarGestor`. |
| [`../src/servidor.ts`](../src/servidor.ts) | El punto de entrada de producción. |
| [`../src/servidor-pruebas.ts`](../src/servidor-pruebas.ts) | El arranque de pruebas. |
| [`../src/mcp/llamante.ts`](../src/mcp/llamante.ts) | El `Llamante`. |
| [`../src/dominio/repositorio.ts`](../src/dominio/repositorio.ts) | El acceso SQL. |
| [`../tsconfig.json`](../tsconfig.json) | Qué se excluye de `dist/`. |
| [`../Dockerfile`](../Dockerfile) | La imagen que construye `make arrancar-ts`. |

<!-- navegacion -->

---

[← 1. Visión general](01-vision-general.md) · [Índice](README.md) · [3. Funcionamiento paso a paso →](03-funcionamiento-paso-a-paso.md)
