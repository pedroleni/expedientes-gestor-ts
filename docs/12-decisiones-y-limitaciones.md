# 12. Decisiones, limitaciones y siguientes pasos

Este apartado reúne las decisiones de diseño de `expedientes-gestor-ts`, las grandes con su ADR y las pequeñas que se ven en el
código, y después las limitaciones conocidas con su consecuencia y lo que se haría para reducirlas. Termina con una hoja de ruta
corta. Está pensado para quien vaya a modificar el servicio o a decidir hasta dónde se puede fiar de él.

## Las cinco decisiones grandes

| ADR | Decisión | Por qué |
| --- | --- | --- |
| [0001](adr/0001-mismo-contrato-que-python.md) | El gestor de Python es la fuente de verdad del contrato. Si algo no cuadra con su cliente, se corrige este servidor; un cambio de contrato se hace en los dos repositorios. | La API, el agente y la web no tienen que enterarse de qué implementación está activa. |
| [0002](adr/0002-mcp-sin-sesion.md) | Streamable HTTP sin sesión: un servidor y un transporte nuevos por petición. | Escala sin estado y es lo que hace el cliente de Python, una conexión por llamada. |
| [0003](adr/0003-token-con-jose-y-reglas-propias.md) | `jose` para la firma y el JWKS; las reglas de las claims, en código propio. | Para aceptar y rechazar los mismos tokens que PyJWT, que `jose` por defecto no hace. |
| [0004](adr/0004-base-compartida-y-cerrojo-de-arranque.md) | En local comparte el Postgres de `expedientes-ia`; aplica su `sql/gestor.sql` bajo el cerrojo consultivo común. | Tres procesos arrancan a la vez sobre la misma base sin pisarse. |
| [0005](adr/0005-unpdf-con-paridad-comprobada.md) | `unpdf` para el texto, con la paridad con `pypdf` comprobada con `pruebas/paridad-pdf.json`. | Todo en Node, sin perder la garantía de que los números y los NIF salen iguales. |

```mermaid
flowchart TB
    base["Mismo contrato que el gestor de Python"]
    base --> a1["0001<br/>Python manda"]
    base --> a2["0002<br/>MCP sin sesión"]
    base --> a3["0003<br/>Token: jose y reglas propias"]
    base --> a4["0004<br/>Base compartida y cerrojo"]
    base --> a5["0005<br/>unpdf con paridad"]
    a1 -.-> l1["Limitación:<br/>dos implementaciones"]
    a3 -.-> l2["Limitación:<br/>reglas a mano"]
    a4 -.-> l3["Limitación:<br/>esquema duplicado"]
    a5 -.-> l4["Limitación:<br/>solo 12 PDF"]
```

## Decisiones menores que se ven en el código

| Decisión | Dónde | Por qué | Lo que cuesta |
| --- | --- | --- | --- |
| `multer` con `memoryStorage()`, un único archivo, diez campos y 10 MB como máximo. Antes de leer el cuerpo se exige `Content-Length` (411 si falta o no es un número) y se corta si supera el máximo más un margen de 64 KB. | `src/bandeja.ts` | Los límites son los del gestor de Python; la memoria evita escribir ficheros temporales, y el PDF acaba en una columna `bytea` de todas formas. | El PDF entero está en memoria mientras se procesa. |
| `cabeceraBearerEstricta`: `Bearer <token>` sin más espacios, comprobado antes de validar. | `src/app.ts` | Sin ella, `requireBearerAuth` se queda con el segundo trozo y aceptaría `Bearer <token> basura`, que en Python da 401. | Una pieza más delante del middleware del SDK. |
| `error_interno` sin mensaje ni traza: en el log solo el tipo del error. | `herramienta` en `src/mcp/servidor-mcp.ts`; `errorInesperado` en `src/app.ts` | El mensaje de una excepción podría llevar argumentos o texto de un documento. | Depurar un fallo exige reproducirlo: el log no cuenta qué pasó, solo de qué tipo fue. |
| Un permiso denegado es un error de herramienta con `permiso_denegado` y ningún dato; a una persona no se le dice si un documento existe. | `src/mcp/servidor-mcp.ts` | No filtrar la existencia de documentos ni de expedientes de otros grupos. | Una persona no distingue «no existe» de «no es tuyo». |
| Logs mínimos: dos niveles (`info` y `aviso`), una línea con el módulo delante, nunca tokens, secretos ni texto de documentos. | `src/registro.ts` | Lo que se escribe en el log no puede filtrar datos. | Poca información operativa por defecto. |
| El embebedor determinista (siempre el eje 1 del vector) y el JWKS falso solo existen en el arranque de pruebas, que no se compila a `dist/` y se niega a arrancar con `NODE_ENV=production`. Además solo se conecta a una base cuyo nombre contenga «test». | `src/servidor-pruebas.ts`, `src/base-de-test.ts`, `tsconfig.json` | Probar el servicio entero sin Entra ni Ollama, sin que ese atajo pueda llegar a producción. | La búsqueda por similitud se prueba con un vector fijo, no con embeddings reales. El bloqueo con `NODE_ENV=production` no tiene test. |
| Imagen en dos fases sobre `node:22-alpine`, con `npm ci --omit=dev` y `USER node`. | `Dockerfile` | La imagen final lleva solo `dist/`, las dependencias de ejecución y `sql/gestor.sql`, y no corre como root. | Ninguna relevante. |
| `ESQUEMA_SQL` permite cambiar la ruta del esquema; la imagen la fija en `/app/sql/gestor.sql`. | `src/db.ts`, `Dockerfile` | Poder aplicar otro fichero sin recompilar. En la imagen coincide con el valor por defecto (`../sql/gestor.sql` desde `dist/db.js`), pero queda explícito. | Otra variable de entorno. |
| `/salud` no toca la base de datos: responde `{"estado": "ok"}`. | `src/app.ts` | Es una comprobación de que el proceso está vivo. | No detecta una base caída. |
| Escucha de errores del pool y de la conexión del cerrojo, con solo el mensaje. | `src/db.ts` | Una conexión ociosa cortada por Postgres emite `error` y, sin escuchador, tumbaría el proceso. | Ninguno. |
| Parada ordenada con `SIGTERM` y `SIGINT`: cierra el servidor y el pool. | `src/arranque.ts` | Los contenedores se paran con `SIGTERM`. | Sin plazo propio: `server.close` espera a las peticiones en curso, y si una se cuelga el proceso no sale hasta que lo mate quien lo para. |
| `x-powered-by` desactivado. | `src/app.ts` | No anunciar el framework. | Ninguno. |

## Limitaciones conocidas

| Limitación | Consecuencia | Mitigación o siguiente paso |
| --- | --- | --- |
| **Dos implementaciones del mismo contrato**, en dos repositorios. | Un cambio de contrato se hace dos veces. Si se separan, nada lo avisa salvo la prueba de interoperabilidad de `expedientes-ia`, que no está en ninguna CI. | Ejecutar esa prueba en la CI de `expedientes-ia`, o definir el contrato en un esquema compartido. |
| **Base compartida en local**: el gestor lee la base de `expedientes-ia` y no tiene su propia pila. | Para arrancarlo o probarlo en local hace falta un Postgres con pgvector, que es el de ese repositorio (la CI de este levanta su propio servicio `pgvector/pgvector:pg17`). | Un despliegue real debería darle su propia base ([0004](adr/0004-base-compartida-y-cerrojo-de-arranque.md)). Hoy ni el gestor de Python la tiene: en Azure, `infra/main.bicep` le pasa la misma `DATABASE_URL` que a la API y al worker. |
| **El esquema `gestor` está escrito dos veces**: `sql/gestor.sql` y `backend/sql/001_esquema.sql` de `expedientes-ia`. La clave del cerrojo (`CLAVE_CERROJO_ARRANQUE`) también está copiada. | Un cambio en esas tablas o en la clave hay que hacerlo en los dos sitios; si no, el gestor arrancaría sobre un esquema distinto. | Una prueba que compare los dos ficheros, o una única fuente del esquema. |
| **Sin despliegue propio en Azure.** `infra/main.bicep` de `expedientes-ia` despliega el gestor de Python (`expedientes.gestor.app:app` con `uvicorn`); este repositorio no tiene infraestructura. | Es una alternativa para local y para las pruebas, no el servicio que corre en la nube. | Un módulo de Container App con la imagen de este `Dockerfile`, su propia base y las mismas variables (`GESTOR_HOSTS_PERMITIDOS`, `GESTOR_URL_RECURSO`). |
| **Diferencias con Python** (caducidad sin margen en `/mcp`, `error_interno`, cabecera estricta, textos de error HTTP). | Un cliente que dependa de esos detalles vería otra cosa. El cliente del agente decide por código de estado y por `permiso_denegado`, así que los textos no le afectan; la caducidad sí puede darle un 401 que Python no daría, con un token usado en el minuto siguiente a su `exp`. | Están en [el apartado 11](11-equivalencias-con-python.md) y en el [ADR 0001](adr/0001-mismo-contrato-que-python.md). |
| **La paridad de `unpdf` con `pypdf` vale para los 12 PDF de demostración**, no para cualquier PDF. | Otro documento podría dar un texto algo distinto y, en un caso raro, otros números o NIF. | Añadir PDF reales anonimizados a `pruebas/pdf/` y regenerar `paridad-pdf.json` ([0005](adr/0005-unpdf-con-paridad-comprobada.md)). |
| **`paridad-pdf.json` es una fotografía de Python** que se regenera a mano. | Si cambian los PDF de `expedientes-ia` o su extractor y no se copian ni se regenera el JSON, la prueba compara con una versión antigua. | Automatizar la regeneración o fallar si los PDF cambian sin regenerar. |
| **Sin OCR**: un PDF escaneado, sin capa de texto, se rechaza con 422 («El PDF no tiene texto»). | El PDF no entra en la bandeja. | Un paso de OCR antes de extraer, si el negocio lo pide; no está implementado. |
| **`extraerTexto` corre en el mismo proceso y sin plazo.** `unpdf` usa su propia compilación de PDF.js, que analiza el PDF en el bucle de eventos (sin worker), y no hay límite de tiempo ni de páginas. En Python, `pypdf` corre en un hilo aparte (`asyncio.to_thread`), aunque tampoco tiene plazo. | Un PDF de hasta 10 MB costoso de analizar puede frenar todas las peticiones del gestor, también `/mcp`, mientras dura. | Extraer en un `worker_thread` con un plazo y un máximo de páginas. |
| **`consulta` de `buscar_expedientes` no tiene tope de longitud** en su esquema de zod (`z.string()`, como el `consulta: str` de Python). | Solo la limita el tamaño máximo del cuerpo que acepta el transporte del SDK (4 MiB por defecto en la versión instalada), y se manda entera al proveedor de embeddings. | Un `.max()` en el esquema; es un cambio de contrato, así que va también en Python ([0001](adr/0001-mismo-contrato-que-python.md)). |
| **Las reglas de las claims están escritas a mano** para igualar a PyJWT. | Si PyJWT o Entra cambian su comportamiento, hay que ajustarlas. | Los tests de `src/identidad/validador.test.ts` cubren cada motivo de rechazo ([0003](adr/0003-token-con-jose-y-reglas-propias.md)). |
| **Ningún test fija que el SDK no dé margen en `exp`.** En `/mcp`, la caducidad la decide `requireBearerAuth` con el `expiresAt` del verificador; `validador.test.ts` solo prueba el margen de 60 s del validador. | Si otra versión del SDK cambiara cómo trata `expiresAt`, la caducidad en `/mcp` cambiaría sin que falle ningún test. | Un test por HTTP con un token caducado hace menos de 60 s: 401 en `/mcp` y 201 en `POST /bandeja`. |
| **`servidor-pruebas.ts` se niega a arrancar con `NODE_ENV=production`, pero sin test.** | Si esa comprobación se rompiera, nada lo avisaría; quedan las otras dos barreras: no está en `dist/` y solo trabaja contra una base con «test» en el nombre. | Un test que lo lance con `NODE_ENV=production` y compruebe que sale con código 1. |
| **Servidor y transporte nuevos por petición** y sin notificaciones del servidor al cliente. | Un trabajo pequeño repetido en cada llamada; un cliente que espere abrir un flujo con `GET` recibe 405. | Aceptado ([0002](adr/0002-mcp-sin-sesion.md)); si hiciera falta, un transporte con sesión. |
| **Sin trazas ni métricas.** Los logs son de dos niveles y sin traza. | Diagnosticar en producción es lento. | Registrar un identificador de petición (sin datos) y añadir métricas sin contenido de documentos. |
| **Lo que no hace la CI de este repositorio:** no ejecuta la prueba de interoperabilidad con el cliente real de Python (vive en `expedientes-ia`). | Una divergencia con el cliente real solo se ve al ejecutarla a mano. | Como en la primera fila. |

## Hoja de ruta

```mermaid
flowchart LR
    a["Ahora<br/>Contrato cumplido y<br/>paridad en 12 PDF"] --> b["Primero<br/>Prueba de interoperabilidad<br/>en una CI"]
    b --> c["Después<br/>Comparar los dos esquemas SQL<br/>y la clave del cerrojo"]
    c --> d["Más adelante<br/>Más PDF en la paridad"]
    d --> e["Si se necesita<br/>Despliegue propio en Azure<br/>con su base"]
```

1. **Que una CI ejecute la interoperabilidad con el cliente real.** Es lo único que avisa de que los dos gestores se han
   separado.
2. **Comprobar automáticamente que `sql/gestor.sql` y el esquema `gestor` de `expedientes-ia` coinciden**, y la clave del cerrojo.
3. **Ampliar la paridad** con más PDF de demostración, también con tablas y varias columnas, y regenerar `paridad-pdf.json`.
4. **Un despliegue propio** (imagen, Container App y base) solo si el gestor de TypeScript va a sustituir al de Python en la nube.
5. **Más observabilidad** (identificador de petición y métricas) sin escribir tokens ni texto de documentos.

> [!NOTE]
> Es una lista de lo razonable, no un compromiso: nada de esto está empezado en el código.

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`src/app.ts`](../src/app.ts) | `cabeceraBearerEstricta`, `manejadorMcp` sin sesión, `metodoNoPermitido`, `errorInesperado` y `/salud`. |
| [`src/mcp/servidor-mcp.ts`](../src/mcp/servidor-mcp.ts) | Las herramientas, `permiso_denegado` y `error_interno`. |
| [`src/bandeja.ts`](../src/bandeja.ts) | `multer` en memoria, límite de 10 MB y los mensajes 422. |
| [`src/identidad/validador.ts`](../src/identidad/validador.ts) | `ValidadorEntra` y `verificarTokenGestor`. |
| [`src/db.ts`](../src/db.ts) | El cerrojo de arranque y `aplicarEsquema`. |
| [`src/dominio/texto.ts`](../src/dominio/texto.ts) | La extracción con `unpdf`. |
| [`src/servidor-pruebas.ts`](../src/servidor-pruebas.ts) | El arranque de pruebas con el embebedor determinista. |
| [`src/registro.ts`](../src/registro.ts) | El log mínimo. |
| [`sql/gestor.sql`](../sql/gestor.sql) | El esquema idempotente. |
| [`pruebas/paridad-pdf.json`](../pruebas/paridad-pdf.json) | La fotografía de `pypdf`. |
| [`Dockerfile`](../Dockerfile) | La imagen en dos fases con `USER node`. |

<!-- navegacion -->

---

[← 11. Equivalencias con el gestor de Python](11-equivalencias-con-python.md) · [Índice](README.md) · [13. Glosario →](13-glosario.md)
