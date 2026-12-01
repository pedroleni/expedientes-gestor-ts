# 3. Funcionamiento paso a paso

Este apartado recorre, con diagramas de secuencia, lo que pasa en el gestor en los cinco momentos que importan:
el arranque, una subida a la bandeja, el agente que lee y busca por MCP, una persona que archiva y los casos en
que algo falla. Es para quien quiere ver el sistema en movimiento antes de bajar al detalle. Cada recorrido enlaza
con el apartado que lo explica a fondo.

## El arranque

`servidor.ts` solo llama a `arrancarGestor()`. Todo lo demás está en `arranque.ts`. El cerrojo hace que API,
worker y gestor no apliquen el esquema a la vez cuando arrancan juntos.

```mermaid
sequenceDiagram
    participant S as servidor.ts
    participant A as arranque.ts
    participant C as config.ts
    participant D as db.ts
    participant P as Postgres
    participant H as Servidor HTTP
    S->>A: arrancarGestor()
    A->>C: leerAjustes()
    C-->>A: ajustes del entorno
    A->>C: comprobarConfigAzure(ajustes)
    A->>D: crearPool(databaseUrl)
    A->>D: conCerrojoDeArranque(aplicarEsquema)
    loop hasta tomarlo o 60 s
        D->>P: pg_try_advisory_lock
        P-->>D: conseguido o no
    end
    D->>P: ejecuta sql/gestor.sql
    D->>P: pg_advisory_unlock
    A->>H: crearApp(...).listen(PUERTO)
    H-->>A: escuchando, por defecto en 8001
    Note over A,H: SIGTERM o SIGINT cierran el servidor y el pool, y salen con 0
```

1. `leerAjustes` lee las variables de entorno con sus valores por defecto. Con `PROVEEDOR_IA=azure`,
   `comprobarConfigAzure` se niega a seguir si hay `AZURE_OPENAI_API_KEY` o `AZURE_OPENAI_AD_TOKEN`: solo se usa
   Entra ID.
2. `conCerrojoDeArranque` abre una conexión propia, fuera del pool, y espera el cerrojo con `pg_try_advisory_lock`
   y pausas de 200 ms, hasta 60 s. Dentro, `aplicarEsquema` ejecuta `sql/gestor.sql` (idempotente) y libera.
3. Escucha en `PUERTO` (8001 por defecto).
4. Con `SIGTERM` o `SIGINT` cierra el servidor y el pool y sale con código 0.

Si algo falla antes de escuchar, el proceso sale con código 1 y escribe solo el mensaje del error. Detalle del
esquema y del cerrojo en [7. Datos y persistencia](07-datos-y-persistencia.md); variables y comandos en
[9. Desarrollo en local](09-desarrollo-local.md).

## Una subida a `POST /bandeja`

La API sube aquí el PDF con el token OBO de quien lo sube. El token se valida antes de leer el cuerpo: así un
llamante sin permiso no consigue que el gestor procese nada.

```mermaid
sequenceDiagram
    participant API as API de expedientes-ia
    participant B as bandeja.ts
    participant V as ValidadorEntra
    participant M as multer
    participant T as extraerTexto
    participant R as repositorio.ts
    participant P as Postgres
    API->>B: POST /bandeja con Bearer OBO y multipart
    B->>V: validar(token)
    V-->>B: Identidad con ámbitos y grupos
    B->>B: ¿tiene Documentos.Gestionar?
    B->>B: Content-Length dentro del máximo
    B->>M: leer el campo archivo
    M-->>B: nombre y bytes
    B->>T: extraerTexto(pdf)
    T-->>B: texto del PDF
    B->>R: guardarDocumento con los grupos del token
    R->>P: INSERT en gestor.documentos
    P-->>R: id
    R-->>B: documento_id
    B-->>API: 201 con documento_id
```

Lo importante: los grupos que podrán ver el documento son los del token de quien lo sube, nunca un dato de la
petición. Los números de procedimiento y los NIF los saca el propio gestor del texto. Si el archivo supera 10 MB,
no es un PDF, no tiene texto o falta, responde 422; sin `Content-Length`, 411. Detalle en
[6. La bandeja y la extracción del texto](06-bandeja-y-extraccion.md).

## El agente lee un documento y busca expedientes por MCP

El worker del agente llama con el token de aplicación de la API. Cada llamada abre una conexión nueva: el gestor no
guarda sesión, así que en cada `POST /mcp` crea un servidor y un transporte y los cierra al terminar.

```mermaid
sequenceDiagram
    participant W as Agente
    participant E as Express
    participant B as requireBearerAuth
    participant V as verificarTokenGestor
    participant H as Herramienta
    participant EM as Embebedor
    participant P as Postgres
    W->>E: POST /mcp, leer_documento, Bearer de aplicación
    E->>B: cabecera Bearer bien formada
    B->>V: verificar el token
    V-->>B: Identidad, aplicación con Documentos.Leer
    B->>E: Llamante en authInfo
    E->>E: Host permitido y sin Origin
    E->>H: servidor y transporte nuevos
    H->>H: el llamante es agente
    H->>P: obtenerDocumento
    P-->>H: fila del documento
    H-->>W: texto, procedimientos y NIF
    W->>E: POST /mcp, buscar_expedientes
    Note over E,H: Mismas barreras en cada llamada
    H->>EM: embeber(consulta)
    EM-->>H: vector de 768 dimensiones
    H->>P: buscarExpedientes dentro de los grupos del documento
    P-->>H: hasta 5 candidatos
    H-->>W: candidatos
```

Una persona también puede llamar a `leer_documento` y `describir_expedientes` con su token OBO, pero solo ve lo
que comparte con sus grupos. `buscar_expedientes` es solo del agente, y los grupos de la búsqueda los pone el
gestor (los guardados con el documento), no quien llama. Detalle de cada herramienta en
[4. El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md) y de la validación en
[5. Identidad: el token de Entra ID](05-identidad-y-token.md).

## Una persona archiva con su token OBO

Archivar es la única herramienta que cambia estado, y solo puede hacerlo una persona. El agente propone, pero quien archiva es
una persona con su propio token.

```mermaid
sequenceDiagram
    participant API as API de expedientes-ia
    participant E as Express
    participant H as archivar_documento
    participant R as repositorio.ts
    participant P as Postgres
    API->>E: POST /mcp, archivar_documento, Bearer OBO
    E->>E: cabecera, token, Host y Origin
    E->>H: servidor y transporte nuevos
    H->>H: el llamante es persona
    H->>R: obtenerDocumento, y describirExpedientes con los grupos de la persona
    R-->>H: documento y expediente visible, o nada
    H->>H: el grupo del expediente está entre los del documento
    H->>R: archivar
    R->>P: BEGIN y SELECT FOR UPDATE
    alt sin expediente todavía
        R->>P: UPDATE a archivado y COMMIT
        R-->>H: true
        H-->>API: archivado true, ya_estaba false
    else ya en ese expediente
        R->>P: COMMIT
        R-->>H: false
        H-->>API: archivado true, ya_estaba true
    else ya en otro expediente
        R->>P: ROLLBACK
        R-->>H: DocumentoYaArchivado
        H-->>API: error ya_archivado_en_otro_expediente
    end
```

El grupo del expediente tiene que estar entre los de la persona y entre los guardados con el documento. Es
idempotente: archivar dos veces en el mismo expediente no falla y responde `ya_estaba: true`. La fila se bloquea
mientras tanto, así que dos llamadas simultáneas no archivan dos veces. Detalle en
[4. El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md) y en
[7. Datos y persistencia](07-datos-y-persistencia.md).

## Cuando algo falla

Al atender una petición, el gestor responde con códigos fijos y sin detalles internos: ni el token, ni el mensaje de
una excepción inesperada, ni texto de un documento aparecen en la respuesta ni en el log. Lo único que no es un
código del gestor es el error de validación de los argumentos, que escribe el SDK.

| Qué pasa | Dónde | Qué responde | Dónde se explica |
| --- | --- | --- | --- |
| Cabecera `Authorization` mal formada en `/mcp` (no es `Bearer <token>` sin más espacios). | `cabeceraBearerEstricta` | 401, con `WWW-Authenticate` y `error_description` «Invalid Authorization header format, expected 'Bearer TOKEN'». | [5. Identidad](05-identidad-y-token.md) |
| Sin token, token no válido o sin ámbitos ni roles, o de aplicación que no pidió la API, en `/mcp`. | `requireBearerAuth` con `verificarTokenGestor` | 401 con «Token no válido» (sin cabecera, «Missing Authorization header»; con el `exp` pasado hace menos de 60 s, «Token has expired»). | [5. Identidad](05-identidad-y-token.md) |
| `Host` no permitido en `/mcp` (con un token válido). | `seguridadDelTransporte` | 421 `Invalid Host header`. | [8. Seguridad](08-seguridad.md) |
| Llega una cabecera `Origin` a `/mcp` (con un token válido y un `Host` permitido). | `seguridadDelTransporte` | 403 `Invalid Origin header`. | [8. Seguridad](08-seguridad.md) |
| Sin token o token no válido en `POST /bandeja`. | `identidadConAmbito` | 401 `{"detail": "Falta el token de acceso"}` o `"Token de acceso no válido"`. | [6. La bandeja](06-bandeja-y-extraccion.md) |
| Falta el ámbito `Documentos.Gestionar` en `POST /bandeja`, por ejemplo con un token de aplicación. | `identidadConAmbito` | 403 `{"detail": "Falta el ámbito Documentos.Gestionar"}`. | [6. La bandeja](06-bandeja-y-extraccion.md) |
| Argumentos que no cumplen el esquema de la herramienta (por ejemplo, más de 50 NIF). | El SDK, con el esquema de zod | Error de herramienta con el mensaje de validación del SDK («MCP error -32602: Input validation error: …»); la herramienta no se ejecuta. | [4. El servidor MCP](04-servidor-mcp-y-herramientas.md) |
| Permiso denegado en una herramienta: llamante que no puede usarla, grupo distinto, expediente que no ve. Para una persona incluye un documento que no existe. | Herramienta MCP | Error de herramienta `permiso_denegado`, sin ningún dato. | [4. El servidor MCP](04-servidor-mcp-y-herramientas.md) |
| `leer_documento` de un documento que no existe, llamado por el agente. | `leer_documento` | Error de herramienta `documento_no_encontrado`. | [4. El servidor MCP](04-servidor-mcp-y-herramientas.md) |
| `archivar_documento` de un documento ya archivado en otro expediente. | `archivar_documento` | Error de herramienta `ya_archivado_en_otro_expediente`. | [4. El servidor MCP](04-servidor-mcp-y-herramientas.md) |
| Excepción inesperada dentro de una herramienta. | `herramienta` | Error de herramienta `error_interno`; en el log, solo el tipo del error. | [4. El servidor MCP](04-servidor-mcp-y-herramientas.md) |
| Excepción inesperada fuera de las herramientas. | `errorInesperado` | 500 `{"detail": "Internal Server Error"}`; si la respuesta ya había empezado, se corta la conexión. | [8. Seguridad](08-seguridad.md) |
| Un método que no es `POST` (`GET`, `DELETE`…) sobre `/mcp`, con token válido, `Host` permitido y sin `Origin`. | `metodoNoPermitido` | 405 con `Allow: POST`. | [4. El servidor MCP](04-servidor-mcp-y-herramientas.md) |

> [!NOTE]
> Un documento inexistente tiene dos respuestas según quién pregunta: el agente recibe `documento_no_encontrado`
> y una persona, `permiso_denegado`, para no revelarle si el documento existe. Lo mismo pasa en
> `archivar_documento`, que solo la hace una persona: un documento que no existe da `permiso_denegado`.

Los errores de la bandeja (422 con `El archivo no es un PDF`, `El PDF no tiene texto`,
`El archivo supera el máximo de 10 MB` o `Falta el archivo`, 411 y 400) están en
[6. La bandeja y la extracción del texto](06-bandeja-y-extraccion.md).

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`../src/arranque.ts`](../src/arranque.ts) | El arranque y la parada ordenada. |
| [`../src/db.ts`](../src/db.ts) | `conCerrojoDeArranque` y `aplicarEsquema`. |
| [`../src/bandeja.ts`](../src/bandeja.ts) | `POST /bandeja`: token, ámbito, multipart y errores. |
| [`../src/app.ts`](../src/app.ts) | Las barreras de `/mcp`, `metodoNoPermitido` y `errorInesperado`. |
| [`../src/mcp/servidor-mcp.ts`](../src/mcp/servidor-mcp.ts) | Las herramientas, `permiso_denegado`, `error_interno`. |
| [`../src/dominio/repositorio.ts`](../src/dominio/repositorio.ts) | `guardarDocumento`, `buscarExpedientes` y `archivar`. |
| [`../src/identidad/validador.ts`](../src/identidad/validador.ts) | `verificarTokenGestor`. |

<!-- navegacion -->

---

[← 2. Arquitectura](02-arquitectura.md) · [Índice](README.md) · [4. El servidor MCP y las herramientas →](04-servidor-mcp-y-herramientas.md)
