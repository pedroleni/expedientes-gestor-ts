# 10. Calidad, tests y CI

Este apartado explica cómo se comprueba que el gestor funciona y sigue funcionando: qué prueba cada fichero de tests, cuáles necesitan una base de datos real, qué ayudas hay en `pruebas/`, qué hace la puerta de calidad (`npm run puerta`), en qué se parece y en qué se diferencia de la CI, cómo se comprueba la paridad del PDF con Python y cómo se prueba el gestor con el cliente real de `expedientes-ia`. Es para quien vaya a tocar código y quiera saber qué tiene que estar en verde antes de fusionar. Para arrancar el servicio en local, ver [Desarrollo en local](09-desarrollo-local.md).

## Las capas de comprobación

Hay cuatro capas, de la más barata a la más cara. Las tres primeras son la puerta (y la CI, que hace lo mismo); la cuarta vive en otro repositorio y se lanza a mano.

```mermaid
flowchart TD
    subgraph puerta["Puerta de calidad y CI: este repositorio"]
        tipos["1. Tipos<br/>tsc con dos tsconfig"] --> lint["2. Lint<br/>eslint con reglas con tipos"]
        lint --> tests["3. Tests con vitest<br/>unitarios y contra Postgres de test"]
        tests --> build["Build<br/>tsc a dist"]
    end
    tests -.->|"paridad del PDF"| paridad["paridad-pdf.json<br/>generado por Python"]
    puerta -.->|"no la incluye"| interop["4. Interoperabilidad<br/>cliente MCP real de Python<br/>make tests-ts en expedientes-ia"]
```

| Capa | Qué detecta | Dónde se ejecuta |
| --- | --- | --- |
| Tipos | Errores de tipos en el código de producción y en los tests. | `npm run typecheck`, en la puerta y en la CI. |
| Lint | Promesas sin esperar, usos peligrosos de `any` y demás reglas de `typescript-eslint` con información de tipos. | `npm run lint`, en la puerta y en la CI. |
| Tests | Comportamiento: permisos, validación del token, bandeja, SQL, extracción del texto. | `npx vitest run`, en la puerta y en la CI. |
| Build | Que el código de producción compila a `dist/` sin los ficheros de pruebas. | `npm run build`, en la puerta y en la CI. |
| Interoperabilidad | Que el cliente de Python del agente sigue entendiendo a este servidor. | `make tests-ts` desde `expedientes-ia`. Ni la puerta ni la CI la ejecutan. |

## Qué prueba cada fichero de tests

Los tests viven junto al código que prueban (`src/**/*.test.ts`). La columna `it(` es el número de llamadas a `it(` que cuenta `grep`; la de casos es lo que ejecuta vitest, porque cada `it.each` se expande en un caso por fila. Suman 160 `it(` y 239 casos.

| Fichero | `it(` | Casos | Postgres | Qué prueba |
| --- | ---: | ---: | :---: | --- |
| [`src/app.test.ts`](../src/app.test.ts) | 3 | 3 | No | `GET /salud` y `errorInesperado`: 500 sin el mensaje del error y corte de la conexión si la respuesta ya había empezado. |
| [`src/base-de-test.test.ts`](../src/base-de-test.test.ts) | 4 | 4 | No | `comprobarBaseDeTest`: acepta bases con «test» en el nombre, rechaza la de la demo y no deja la URL en el mensaje. |
| [`src/config.test.ts`](../src/config.test.ts) | 6 | 8 | No | `leerAjustes` (mismos valores por defecto que Python, hosts separados por comas, proveedor desconocido) y `comprobarConfigAzure`. |
| [`src/configuracion.test.ts`](../src/configuracion.test.ts) | 9 | 9 | Sí | `/mcp`: hosts permitidos, `Origin`, URL del recurso y metadatos del recurso protegido. |
| [`src/db.test.ts`](../src/db.test.ts) | 7 | 7 | Sí | `conCerrojoDeArranque`, `aplicarEsquema` y `prepararBaseTest`. |
| [`src/bandeja.test.ts`](../src/bandeja.test.ts) | 21 | 33 | Sí | `POST /bandeja`: rechazos 401, 403, 411 y 422, límites de tamaño y de campos, grupos del token y `nombreSeguro`. |
| [`src/mcp/permisos.test.ts`](../src/mcp/permisos.test.ts) | 33 | 33 | Sí | Los permisos de las cuatro herramientas por HTTP con tokens firmados, los errores inesperados y el contrato de las herramientas. |
| [`src/identidad/validador.test.ts`](../src/identidad/validador.test.ts) | 44 | 85 | No | `ValidadorEntra` y `verificarTokenGestor`: cada regla de validación del token, con su caso rechazado. |
| [`src/dominio/texto.test.ts`](../src/dominio/texto.test.ts) | 3 | 27 | No | `extraerTexto` y la paridad con `pypdf` en los 12 PDF de demostración. |
| [`src/dominio/embeddings.test.ts`](../src/dominio/embeddings.test.ts) | 8 | 8 | No | Los embebedores de Ollama y de Azure, con la respuesta del proveedor simulada. |
| [`src/dominio/repositorio.test.ts`](../src/dominio/repositorio.test.ts) | 17 | 17 | Sí | El SQL: guardar, obtener, buscar, describir, archivar e insertar expedientes. |
| [`src/dominio/extractores.test.ts`](../src/dominio/extractores.test.ts) | 5 | 5 | No | Números de procedimiento y NIF, incluidos los límites de palabra Unicode. |
| **Total** | **160** | **239** | | |

Cinco ficheros usan Postgres real (99 casos) y siete no (140 casos). Los que no lo usan no necesitan nada instalado aparte de Node. `app.test.ts` crea un pool contra una dirección que no existe, para comprobar que `/salud` responde sin tocar la base.

> [!NOTE]
> Los números salen de contar `it(` con `grep` y de ejecutar vitest con el reporte JSON (239 casos en 12 ficheros). Si añades tests, la tabla se queda atrás: vuelve a contar.

### Unitarios y contra Postgres real

No hay un directorio ni un nombre que separe unos de otros: lo decide si el test llama a `prepararBaseTest()` (o a `URL_TEST`). Esa separación responde a la norma `TEST-03` de [`clean-code.md`](clean-code.md): nada de red real. Entra ID se sustituye por un JWKS local, los embeddings por un embebedor falso, y la única dependencia real admitida es el Postgres de test que indica `DATABASE_URL_TEST`.

- **Sin base de datos:** el validador de tokens, los extractores, el texto, los embeddings y la configuración. Se ejecutan en milisegundos.
- **Con Postgres:** todo lo que escribe o lee en `gestor.*`, y también los tests por HTTP de permisos, bandeja y configuración, porque levantan la aplicación completa con un pool real.

Los ficheros con Postgres comparten una única base, así que `vitest.config.ts` desactiva el paralelismo entre ficheros (ver más abajo).

### Los tests que portan uno de Python

Un test portado lleva el nombre del test de Python del que procede (norma `TEST-05`), para poder comparar los dos conjuntos a ojo.

| Fichero TS | Tests de `expedientes-ia` de los que procede | Cómo se ve |
| --- | --- | --- |
| [`src/mcp/permisos.test.ts`](../src/mcp/permisos.test.ts) | `backend/tests/gestor/test_permisos_mcp.py` | La cabecera del fichero lo dice. Los nombres son los de Python (`app no puede archivar`, `persona ajena no lee`...). |
| [`src/bandeja.test.ts`](../src/bandeja.test.ts) | `backend/tests/gestor/test_bandeja.py` | La cabecera lo dice; la extracción del texto está en `texto.test.ts`. |
| [`src/configuracion.test.ts`](../src/configuracion.test.ts) | `backend/tests/gestor/test_configuracion.py` | La cabecera lo dice. |
| [`src/identidad/validador.test.ts`](../src/identidad/validador.test.ts) | `backend/tests/identidad/test_tokens_entra.py` | Los nombres son los de Python en camelCase: `tokenValidoDaIdentidad` es `test_token_valido_da_identidad`. |

En los cuatro hay más casos en TypeScript que tests en Python (por ejemplo, 33 `it(` frente a 23 `def test_` en los permisos): el gestor en TypeScript añade comprobaciones de lo que `jose`, Express y el SDK hacen distinto, como las fechas no finitas, los `kid` que no son cadena o el límite de campos del formulario. [Equivalencias con el gestor de Python](11-equivalencias-con-python.md) explica esas diferencias.

## Lo que ayuda a los tests: `pruebas/`

La carpeta `pruebas/` no es código de producción ni se compila a `dist/`. Reúne lo que varios tests necesitan.

| Fichero | Qué aporta |
| --- | --- |
| [`pruebas/claves.ts`](../pruebas/claves.ts) | Una clave RSA creada al vuelo (`crearClaveDePrueba`), un JWKS falso (`jwksFalso`), `firmarToken` y `claimsEntra` con las claims de un token v2 de Entra ID. Los GUID de tenant, aplicaciones, personas y grupos son ficticios. Nada de claves en el repositorio (norma `SEG-02`). |
| [`pruebas/pdf.ts`](../pruebas/pdf.ts) | `pdfConTexto` y `pdfSinTexto`: PDF mínimos de una página A4, construidos a mano en memoria, para la bandeja. |
| [`pruebas/apoyo-db.ts`](../pruebas/apoyo-db.ts) | `URL_TEST`, `vector` (un vector de 768 posiciones apuntando a un eje) y `prepararBaseTest`, que comprueba que la base es de test, aplica el esquema bajo el cerrojo, vacía `gestor.documentos` y `gestor.expedientes` y carga dos expedientes. |
| [`pruebas/apoyo-gestor.ts`](../pruebas/apoyo-gestor.ts) | Los expedientes y el texto de demanda de ejemplo, `tokenAgente` y `tokenPersona`, `validadorDePrueba`, `EmbebedorFalso`, `servir` (levanta una app en un puerto libre) y `llamarHerramienta` con un cliente MCP real. |
| [`pruebas/crear-base-test.ts`](../pruebas/crear-base-test.ts) | Crea la base de test si no existe. Solo la crea, nunca borra. Lo llama la puerta. |
| `pruebas/pdf/` y [`pruebas/paridad-pdf.json`](../pruebas/paridad-pdf.json) | Los 12 PDF de demostración y lo que Python extrae de ellos (ver «La paridad del PDF»). |

Dos protecciones evitan estropear una base de verdad. `comprobarBaseDeTest` ([`src/base-de-test.ts`](../src/base-de-test.ts)) lanza un error si el nombre de la base no contiene «test», y la llaman `prepararBaseTest`, `crear-base-test.ts` y `servidor-pruebas.ts` antes de vaciar tablas o aceptar tokens falsos. Además, `prepararBaseTest` solo vacía las tablas del esquema `gestor`.

> [!IMPORTANT]
> Los tests no tocan la base de la demo (`expedientes`). Su URL por defecto es `postgresql://expedientes:expedientes@localhost:5433/expedientes_test_ts`, la base de test del Postgres de `expedientes-ia`.

## La puerta de calidad paso a paso

La puerta es [`scripts/puerta.sh`](../scripts/puerta.sh) y se lanza con `npm run puerta`. Es lo que tiene que estar en verde antes de fusionar. Ejecuta los pasos aunque uno falle, para dar el resumen completo, y sale con código 1 si falla alguno.

```mermaid
flowchart TD
    inicio["npm run puerta"] --> modulos{"¿Existe<br/>node_modules?"}
    modulos -->|"no"| ci["npm ci"]
    modulos -->|"sí"| base
    ci --> base["tsx pruebas/crear-base-test.ts<br/>crea expedientes_test_ts si falta"]
    base --> p1["tsc --noEmit<br/>npm run typecheck"]
    p1 --> p2["eslint<br/>npm run lint"]
    p2 --> p3["vitest<br/>npx vitest run"]
    p3 --> p4["build<br/>npm run build"]
    p4 --> resumen{"¿Algún paso<br/>ha fallado?"}
    resumen -->|"no"| verde["Puerta en verde<br/>código 0"]
    resumen -->|"sí"| rojo["Puerta en rojo<br/>código 1"]
```

1. **Preparación.** Fija `DATABASE_URL_TEST` (por defecto, `expedientes_test_ts` en `localhost:5433`), instala las dependencias con `npm ci` si no hay `node_modules` y ejecuta `pruebas/crear-base-test.ts`. Si no puede crear la base, avisa y sigue: vitest puede fallar después.
2. **`tsc --noEmit`** (`npm run typecheck`): comprueba los tipos dos veces, con [`tsconfig.json`](../tsconfig.json) (producción) y con [`tsconfig.pruebas.json`](../tsconfig.pruebas.json) (producción, tests y `pruebas/`).
3. **`eslint`** (`npm run lint`): reglas recomendadas con información de tipos.
4. **`vitest`** (`npx vitest run`): los 239 casos; los 99 de los ficheros que usan Postgres, contra la base de test.
5. **`build`** (`npm run build`, es decir `tsc -p .`): compila a `dist/`. Comprueba que el código de producción compila sin los ficheros excluidos en `tsconfig.json`.

Al final imprime un resumen con una línea `OK` o `FALLA` por paso.

### Resultado real

Ejecutada en esta máquina con el Postgres de `expedientes-ia` ya levantado en `localhost:5433` (no se arrancó ni se paró nada):

```
==== Resumen de la puerta ====
OK     tsc --noEmit
OK     eslint
OK     vitest
OK     build
Puerta en verde.
```

Vitest informó de `Test Files  12 passed (12)` y `Tests  239 passed (239)`, en unos 5 segundos. La puerta entera tardó algo más de 10 segundos.

## La CI y en qué se parece a la puerta

La CI es [`.github/workflows/ci.yml`](../.github/workflows/ci.yml): un único trabajo, `Gestor TS`, en `ubuntu-latest`, que se ejecuta en cada pull request y en cada push a `main`, con permisos de solo lectura (`contents: read`). Levanta un servicio Postgres con la imagen `pgvector/pgvector:pg17`, usuario y contraseña `expedientes` y base `expedientes_test_ts` en el puerto 5433 del ejecutor, instala Node 22 con la caché de npm y ejecuta los mismos cuatro pasos.

| Aspecto | Puerta (`scripts/puerta.sh`) | CI (`ci.yml`) |
| --- | --- | --- |
| Pasos | `typecheck`, `lint`, `vitest`, `build`. | Los mismos, en el mismo orden. |
| Postgres | El de `expedientes-ia` en `localhost:5433`, que hay que tener levantado. | Un contenedor `pgvector/pgvector:pg17` como servicio del trabajo, que trae ya la base de test. |
| Creación de la base | `pruebas/crear-base-test.ts` la crea si falta. | No hace falta: el servicio ya la crea. |
| Si un paso falla | Sigue con los demás y da el resumen al final. | Se detiene en el primer paso que falla, como cualquier trabajo de GitHub Actions. |
| Instalación | `npm ci` solo si no existe `node_modules`. | `npm ci` siempre. |
| Cuándo | A mano, antes de abrir o fusionar la PR. | Automática en cada PR y en cada push a `main`. |
| Interoperabilidad | No la incluye. | No la incluye. |

Las dos hacen lo mismo con la misma imagen de Postgres (`pgvector/pgvector:pg17`, también la del `docker-compose.yml` de `expedientes-ia`); de Node, la CI usa la 22 y la puerta, la que haya instalada (`engines` pide 22 o superior). Así que una puerta en verde en local debería dar una CI en verde. Si no coinciden, lo primero que hay que mirar es la versión de Postgres y de Node.

## La paridad del PDF

El gestor extrae el texto con `unpdf` y el de Python con `pypdf`, y los dos tienen que sacar los mismos números de procedimiento y NIF de un mismo PDF: si no, un documento produciría candidatos distintos según el gestor que lo reciba. La paridad no se da por supuesta, se comprueba.

```mermaid
flowchart LR
    pdf["12 PDF de demostración<br/>de expedientes-ia"] --> gen["generar_paridad.py<br/>con pypdf"]
    pdf -->|"copia"| copia["pruebas/pdf"]
    gen --> json["pruebas/paridad-pdf.json<br/>texto, procedimientos y NIF"]
    copia --> unpdf["extraerTexto<br/>con unpdf"]
    json --> prueba["texto.test.ts"]
    unpdf --> prueba
    prueba --> res{"¿Mismos números y NIF?<br/>¿Mismo texto salvo espacios?"}
```

[`src/dominio/texto.test.ts`](../src/dominio/texto.test.ts) hace tres cosas:

- Comprueba que `pruebas/pdf/` tiene exactamente los 12 PDF que recoge `paridad-pdf.json`.
- Para cada PDF, compara los números de procedimiento y los NIF que salen del texto de `unpdf` con los que guardó Python. Tienen que ser iguales.
- Para cada PDF, compara el texto después de juntar cada tramo de blancos en un solo espacio, porque `unpdf` y `pypdf` no colocan igual los saltos de línea y los espacios.

Aparte, comprueba que algo que no empieza por `%PDF-` y un PDF corrupto dan el error `no_es_pdf`. El fichero `paridad-pdf.json` lo genera el script `backend/pruebas_interop/generar_paridad.py` de `expedientes-ia`, porque necesita el código de Python. Es una fotografía: si cambian los PDF de demostración o el extractor de Python, hay que volver a copiar los PDF y regenerarlo. La decisión está en el ADR [0005](adr/0005-unpdf-con-paridad-comprobada.md).

## La prueba de interoperabilidad con el cliente de Python

La prueba más exigente no está en este repositorio, porque necesita el cliente real del agente: [`interop_gestor_ts.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/pruebas_interop/interop_gestor_ts.py), en `backend/pruebas_interop/` de `expedientes-ia`. Arranca con `tsx` el servidor de pruebas de este repositorio ([`src/servidor-pruebas.ts`](../src/servidor-pruebas.ts), con un JWKS falso y un embebedor determinista), carga datos con el repositorio de Python y llama a las cuatro herramientas con un `ClienteGestorMCP` real, sin modificarlo. Al final sube un PDF a `POST /bandeja` con `httpx`, como hace la API.

Se lanza con `make tests-ts` desde `expedientes-ia`. El objetivo `tests-ts` de su [Makefile](https://github.com/pedroleni/expedientes-ia/blob/main/Makefile) levanta su Postgres, crea la base `expedientes_test_ts`, hace `npm ci` en la carpeta hermana `expedientes-gestor-ts` si falta `node_modules` y ejecuta el script contra esa base.

La lista `COMPROBACIONES` del script tiene **13 comprobaciones**, que se ejecutan en este orden:

| N.º | Comprobación |
| ---: | --- |
| 1 | `leer_documento` como agente. |
| 2 | `leer_documento` como persona del grupo. |
| 3 | `leer_documento` como persona de otro grupo: `PermisoDenegado`. |
| 4 | `buscar_expedientes` con coincidencia exacta y filtro de grupos. |
| 5 | `buscar_expedientes` por similitud. |
| 6 | `describir_expedientes` como agente. |
| 7 | `describir_expedientes` como persona. |
| 8 | `archivar_documento` como agente: `PermisoDenegado`. |
| 9 | `archivar_documento` como persona con un token OBO. |
| 10 | `archivar_documento` otra vez: `ya_estaba`. |
| 11 | `archivar_documento` en otro expediente: `ErrorGestor`. |
| 12 | Un token no válido: `ErrorGestor`. |
| 13 | `POST /bandeja` con `httpx` y el token de la persona: 201 y un uuid. |

Si algo no cuadra, se corrige el servidor de TypeScript, nunca el cliente de Python: el contrato lo define quien ya funciona. Esta prueba no entra en la puerta ni en la CI de este repositorio; tampoco está en la CI de `expedientes-ia`. Es lo que avisa de que las dos implementaciones se han separado, pero nada obliga a ejecutarla. Ver [Decisiones, limitaciones y siguientes pasos](12-decisiones-y-limitaciones.md).

## Los ficheros de configuración

| Fichero | Qué fija |
| --- | --- |
| [`vitest.config.ts`](../vitest.config.ts) | Solo recoge `src/**/*.test.ts`. `fileParallelism: false`, porque los ficheros comparten una única base de datos y se ejecutan uno tras otro. `testTimeout` de 15 segundos. |
| [`eslint.config.js`](../eslint.config.js) | Ignora `dist`, `node_modules` y `coverage`. Sobre `src/`, `pruebas/` y `vitest.config.ts` aplica las reglas recomendadas de ESLint y las de `typescript-eslint` con información de tipos (`recommendedTypeChecked`), usando `tsconfig.pruebas.json` como proyecto. A `eslint.config.js` solo le aplica las recomendadas de ESLint. |
| [`tsconfig.json`](../tsconfig.json) | El de producción: `target` ES2023, `module` y `moduleResolution` NodeNext, `strict`, `noUncheckedIndexedAccess`, `outDir` `dist`, `rootDir` `src`. Incluye `src` y excluye los `*.test.ts`, `servidor-pruebas.ts` y `base-de-test.ts`, para que nada de pruebas llegue a `dist/` ni a la imagen. |
| [`tsconfig.pruebas.json`](../tsconfig.pruebas.json) | Extiende el anterior, con `rootDir` en la raíz y `noEmit`. Incluye `src`, `pruebas` y `vitest.config.ts` y no excluye nada: es el que ven los tests y ESLint. |

Por eso `npm run typecheck` ejecuta `tsc` dos veces: una con el código que se despliega y otra con todo lo demás.

## Las normas de clean code

[`clean-code.md`](clean-code.md) recoge las normas del repositorio. Son una copia de las de `expedientes-ia` (las de TypeScript que no son de React, todas las de seguridad y todas las de tests), con los mismos identificadores para que una revisión pueda citarlas igual en los dos. La revisión la hace el agente `clean-code` de `expedientes-ia`, en local y sin claves de API, sobre el diff contra `main`; `APROBADO` solo si la puerta está en verde y no hay bloqueantes.

| Norma | Qué dice |
| --- | --- |
| `TS-01` | Nombres de dominio en español y sin abreviaturas opacas; lo técnico con nombre en inglés (`pool`, `token`) se queda. |
| `TS-02` | Lo que llega de fuera se valida: argumentos y salidas de las herramientas con esquemas de zod, sin `any` ni `as` sobre datos externos. Excepción acotada para la respuesta de Ollama o Azure en `embeddings.ts`. |
| `TS-08` | Los errores no se tragan: un `catch` vacío no se admite, y si se ignora uno tiene que verse por qué. |
| `TS-09` | Sin `eslint-disable`, `@ts-ignore` ni `@ts-expect-error` sin motivo escrito. |
| `SEG-01` | Ni tokens, ni secretos, ni texto de documentos ni de consultas, ni el mensaje de una excepción inesperada en logs, errores o respuestas. |
| `SEG-02` | Los secretos salen de variables de entorno; los tests firman con claves generadas al vuelo. |
| `SEG-03` | Los permisos se comprueban siempre en el servidor, con las claims de un token ya validado. |
| `SEG-04` | SQL siempre parametrizado; la única excepción es el nombre de la base en `crear-base-test.ts`, validado antes con `^[a-z0-9_]+$`. |
| `SEG-06` | El texto de los documentos es dato, no instrucción. |
| `TEST-01` | Todo comportamiento nuevo y todo bug corregido llevan su test en el mismo commit. |
| `TEST-02` | Se prueba comportamiento observable, no detalles internos. |
| `TEST-03` | Nada de red real; la única dependencia real es el Postgres de test. |
| `TEST-04` | Tests independientes: limpian lo que crean y no dependen del orden. |
| `TEST-05` | Datos ficticios y mínimos; los tests portados llevan el nombre del original. |
| `TEST-06` | Cada regla de permisos tiene un test del caso permitido y otro del denegado. |

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`scripts/puerta.sh`](../scripts/puerta.sh) | La puerta de calidad. |
| [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) | La CI. |
| [`vitest.config.ts`](../vitest.config.ts) | La configuración de vitest. |
| [`eslint.config.js`](../eslint.config.js) | La configuración de ESLint. |
| [`tsconfig.json`](../tsconfig.json) y [`tsconfig.pruebas.json`](../tsconfig.pruebas.json) | Los dos proyectos de TypeScript. |
| [`package.json`](../package.json) | Los scripts `typecheck`, `lint`, `test`, `build` y `puerta`. |
| [`pruebas/`](../pruebas/apoyo-gestor.ts) | Claves falsas, PDF mínimos, base de test, `apoyo-gestor.ts`, `apoyo-db.ts` y la paridad del PDF. |
| [`src/base-de-test.ts`](../src/base-de-test.ts) | `comprobarBaseDeTest`. |
| [`src/servidor-pruebas.ts`](../src/servidor-pruebas.ts) | El arranque solo para pruebas, que usa la interoperabilidad. |
| [`clean-code.md`](clean-code.md) | Las normas de clean code. |

<!-- navegacion -->

---

[← 9. Desarrollo en local](09-desarrollo-local.md) · [Índice](README.md) · [11. Equivalencias con el gestor de Python →](11-equivalencias-con-python.md)
