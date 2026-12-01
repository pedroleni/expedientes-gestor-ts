# 11. Equivalencias con el gestor de Python

Este gestor es una segunda implementación, en Node y TypeScript, del gestor documental de [`expedientes-ia`](https://github.com/pedroleni/expedientes-ia), que está escrito en Python. Este apartado es el mapa entre las dos: qué fichero y qué función de aquí corresponde a cuál de allí, qué librería hace cada trabajo, en qué se diferencian las dos implementaciones y qué hay que cambiar en los dos repositorios cuando cambia el contrato. Es para quien tenga que mantener las dos o quiera entender una leyendo la otra. Para el porqué de tener dos, ver el ADR [0001](adr/0001-mismo-contrato-que-python.md); el original de Python lo explica en el [ADR 0006](https://github.com/pedroleni/expedientes-ia/blob/main/docs/adr/0006-gestor-en-typescript.md) y en el [apartado 17](https://github.com/pedroleni/expedientes-ia/blob/main/docs/17-gestor-en-typescript.md) de su documentación.

> [!NOTE]
> Las rutas `backend/...` de este apartado son de `expedientes-ia` y llevan enlace a su rama `main` en GitHub. Cada pareja de la tabla se ha comprobado en los dos códigos.

## Las mismas piezas, con otras librerías

El contrato es el mismo: `GET /salud`, `POST /bandeja`, el servidor MCP en `/mcp` con cuatro herramientas y el esquema `gestor` de Postgres. Lo que cambia es con qué se construye cada pieza.

| Trabajo | Python (`expedientes-ia`) | TypeScript (este repositorio) |
| --- | --- | --- |
| Servidor HTTP | FastAPI sobre uvicorn | Express 5 |
| Servidor MCP | La clase `MCPServer` del SDK `mcp` de Python | `McpServer` de `@modelcontextprotocol/sdk` |
| Transporte | `streamable_http_app` del SDK, montado en `/` | `StreamableHTTPServerTransport`, uno nuevo por petición en la ruta `/mcp` |
| Autenticación del MCP | `TokenVerifier` (`VerificadorEntra`) con la autenticación del SDK | `requireBearerAuth` del SDK con un `OAuthTokenVerifier` (`verificador`) |
| Validación del token | PyJWT (`jwt.decode`, `PyJWKClient`) | `jose` (`jwtVerify`, `createRemoteJWKSet`) |
| Esquemas de entrada y salida | pydantic (`BaseModel`, `Field`) | zod (`z.object`, `z.enum`) |
| Formulario multipart | `request.form` de Starlette (con `python-multipart`) | `multer` |
| Extracción de texto del PDF | `pypdf` (`PdfReader`) | `unpdf` (`getDocumentProxy`, `extractText`) |
| Acceso a Postgres | `psycopg` y `psycopg_pool` | `pg` |
| Tipo `vector` | Un literal de texto con `::vector` (`_literal_vector`); el paquete `pgvector` de Python no se importa | `pgvector` para Node (`pgvector/pg`) |
| Llamadas HTTP a Ollama y Azure OpenAI | `httpx` | `fetch` de Node con `AbortSignal.timeout` |
| Identidad gestionada de Azure | `azure-identity` | `@azure/identity` |
| Configuración | `pydantic-settings` (`Ajustes`) | `leerAjustes`, a mano, con las mismas variables |
| Log | el módulo `logging` | `crearRegistro` de [`src/registro.ts`](../src/registro.ts) |
| Tests | pytest | vitest y supertest |

```mermaid
flowchart LR
    subgraph py["expedientes-ia: Python"]
        pyapp["gestor/app.py<br/>FastAPI"] --> pymcp["gestor/servidor_mcp.py<br/>MCPServer y pydantic"]
        pymcp --> pyrepo["gestor/repositorio.py<br/>psycopg"]
        pyapp --> pytok["identidad/tokens_entra.py<br/>PyJWT"]
        pyapp --> pytxt["gestor/texto.py<br/>pypdf"]
    end
    subgraph ts["expedientes-gestor-ts: TypeScript"]
        tsapp["src/app.ts y src/bandeja.ts<br/>Express 5 y multer"] --> tsmcp["src/mcp/servidor-mcp.ts<br/>McpServer y zod"]
        tsmcp --> tsrepo["src/dominio/repositorio.ts<br/>pg"]
        tsapp --> tstok["src/identidad/validador.ts<br/>jose"]
        tsapp --> tstxt["src/dominio/texto.ts<br/>unpdf"]
    end
    pyapp -.->|"mismo contrato"| tsapp
    pyrepo --> bd[("Postgres<br/>esquema gestor")]
    tsrepo --> bd
```

## Fichero a fichero

Las rutas de Python son relativas a `backend/src/expedientes/` de `expedientes-ia`.

| Python | TypeScript | Qué hace |
| --- | --- | --- |
| [`gestor/app.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/gestor/app.py) | [`src/app.ts`](../src/app.ts) y [`src/bandeja.ts`](../src/bandeja.ts) | La aplicación: `/salud`, `/bandeja` y el MCP. En Python todo está en un fichero; aquí `bandeja.ts` guarda la parte de `POST /bandeja`. |
| [`gestor/servidor_mcp.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/gestor/servidor_mcp.py) | [`src/mcp/servidor-mcp.ts`](../src/mcp/servidor-mcp.ts) y [`src/mcp/llamante.ts`](../src/mcp/llamante.ts) | El servidor MCP, las herramientas y el `Llamante`. |
| [`gestor/repositorio.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/gestor/repositorio.py) | [`src/dominio/repositorio.ts`](../src/dominio/repositorio.ts) | El SQL de documentos y expedientes. |
| [`gestor/texto.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/gestor/texto.py) | [`src/dominio/texto.ts`](../src/dominio/texto.ts) | Extracción del texto de un PDF. |
| [`identidad/tokens_entra.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/identidad/tokens_entra.py) | [`src/identidad/validador.ts`](../src/identidad/validador.ts) | `ValidadorEntra`, `Identidad` y `ErrorToken`. |
| [`agente/extractores.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/agente/extractores.py) | [`src/dominio/extractores.ts`](../src/dominio/extractores.ts) | Números de procedimiento y NIF. |
| [`agente/modelos.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/agente/modelos.py) (`Candidato`, `TipoDocumento`) | [`src/dominio/modelos.ts`](../src/dominio/modelos.ts) | Los tipos que viajan por el contrato. |
| [`embeddings.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/embeddings.py) y [`ia_azure.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/ia_azure.py) | [`src/dominio/embeddings.ts`](../src/dominio/embeddings.ts) | Embeddings con Ollama o con Azure OpenAI. |
| [`config.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/config.py) y `comprobar_config_azure` de `ia_azure.py` | [`src/config.ts`](../src/config.ts) | Ajustes y la regla de «sin claves de Azure OpenAI». |
| [`db.py`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/src/expedientes/db.py) | [`src/db.ts`](../src/db.ts) | Pool, cerrojo de arranque y aplicación del esquema. |
| [`sql/001_esquema.sql`](https://github.com/pedroleni/expedientes-ia/blob/main/backend/sql/001_esquema.sql) | [`sql/gestor.sql`](../sql/gestor.sql) | El esquema `gestor`. |
| El `lifespan` de `crear_app` y `uvicorn` | [`src/arranque.ts`](../src/arranque.ts) y [`src/servidor.ts`](../src/servidor.ts) | El arranque. |
| Los tests del gestor (`backend/tests/gestor/` y `backend/tests/identidad/`) | Los `*.test.ts` de `src/` y [`pruebas/`](../pruebas/apoyo-gestor.ts) | Ver [Calidad, tests y CI](10-calidad-tests-y-ci.md). |

`sql/gestor.sql` es solo la parte `gestor` del fichero de Python: el de `expedientes-ia` añade además el esquema `app` (trabajos, hilos y auditoría), que no es de este servicio.

## Función a función

### La aplicación y la bandeja

| Python | TypeScript | Comentario |
| --- | --- | --- |
| `crear_app` | `crearApp` | Las dos construyen la app sin abrir conexiones. Python recibe `ajustes`, `pool`, `validador` y `embeber_consulta`; aquí, un objeto `Dependencias`. |
| `GET /salud` (`salud`) | `app.get("/salud", ...)` | Las dos responden `{"estado": "ok"}`. |
| `subir_a_bandeja` | `manejadorBandeja` | `POST /bandeja`: 201 y `{"documento_id": ...}`. El token se valida antes de leer el cuerpo. |
| `dependencia_identidad(validador, ambito=...)` | `identidadConAmbito` | 401 sin token o con token no válido y 403 si falta el ámbito `Documentos.Gestionar`. |
| `_leer_pdf` | `leerPdf` y `leerFormulario` | 411 sin `Content-Length`, corte antes de leer el cuerpo si pasa de 10 MB más el margen, un solo archivo y como mucho diez campos. |
| `_nombre_seguro` | `nombreSeguro` | Solo el nombre, sin rutas ni caracteres no imprimibles, con 255 caracteres como mucho. |
| `MENSAJES_422`, `_rechazo` | `MENSAJES_422`, `rechazo` | Los mismos cuatro mensajes. |
| `TAMANO_MAXIMO`, `MARGEN_MULTIPART`, `NOMBRE_POR_DEFECTO`, `LONGITUD_MAXIMA_NOMBRE` | Las mismas constantes en `bandeja.ts` | 10 MB, 64 KB, `documento.pdf` y 255. |
| `embeber_consulta_ollama` | `crearEmbebedor` | El embebedor por defecto de la búsqueda. |
| `TransportSecuritySettings(allowed_hosts=...)` | `seguridadDelTransporte` y `hostPermitido` | Hosts permitidos con `:*` para cualquier puerto. Aquí, 421 si el `Host` no vale y 403 si llega `Origin`. |

### El servidor MCP y el llamante

| Python | TypeScript | Comentario |
| --- | --- | --- |
| `crear_servidor` | `crearServidorMcp` | Cuatro herramientas con los mismos nombres, argumentos, salidas y anotaciones. |
| `VerificadorEntra.verify_token` | `verificarTokenGestor` y `verificador` | El token tiene que traer ámbitos o roles, y un token de aplicación solo vale si `azp` es el client id de la API. |
| `Llamante` (dataclass congelada) | `Llamante` (clase con `Object.freeze`) | `es_agente` y `es_persona` son `esAgente` y `esPersona`. |
| `llamante_actual` | `llamanteDe` | Python lo saca del contexto del SDK; aquí, de `authInfo`, y solo vale una instancia de `Llamante` creada por el propio gestor. |
| `DocumentoLeido`, `ResultadoBusqueda`, `ExpedientesDescritos`, `ResultadoArchivo` (pydantic) | Los mismos nombres, con zod | Las salidas estructuradas, con los mismos campos. |
| `_resultado`, `_error`, `_denegado` | `resultado`, `error`, `denegado` | `structured_content` es `structuredContent`; `is_error` es `isError`. |
| `ROL_LEER`, `AMBITO_GESTIONAR`, `PERMISO_DENEGADO`, `DOCUMENTO_NO_ENCONTRADO`, `YA_ARCHIVADO_EN_OTRO`, `MAX_IDS` | Las mismas constantes | Los mismos valores. `MAX_CANDIDATOS` está en `modelos.ts`. |
| `leer_documento`, `buscar_expedientes`, `describir_expedientes`, `archivar_documento` | Las mismas herramientas | Las mismas reglas de permisos. |

### Identidad

| Python | TypeScript | Comentario |
| --- | --- | --- |
| `ValidadorEntra.validar` | `ValidadorEntra.validar` | Mismo nombre y mismo resultado: una `Identidad` o un `ErrorToken` con «Token no válido». |
| `Identidad` | `Identidad` | `es_aplicacion` y `app_id` son `esAplicacion` y `appId`; `expira` es el `exp`. |
| `ErrorToken` | `ErrorToken` | Con un `motivo` interno de una lista cerrada. |
| `_motivo` y `_MOTIVOS_PYJWT` | `motivoDelRechazo`, `motivoDeError` y `motivoDeClaim` | Traducen los errores de la librería a los mismos motivos. |
| `_identidad_desde_claims`, `_cadena`, `_conjunto` | `identidadDesdeClaims`, `cadena`, `conjunto` | Validan el tipo de cada claim. |
| `PyJWKClient` con 300 s de caché y 10 s de plazo | `jwksDeEntra` con `cacheMaxAge: CACHE_JWKS_MS` y `timeoutDuration: PLAZO_JWKS_MS` | La misma caché del conjunto de claves. |
| `CLAIMS_OBLIGATORIAS`, `MARGEN_RELOJ_SEGUNDOS`, `ALGORITMOS`, `MENSAJE_TOKEN_NO_VALIDO` | Las mismas constantes | `exp`, `iat`, `nbf`, `iss`, `aud`, `tid` y `oid`; 60 s; RS256. |

### Datos, texto y arranque

| Python | TypeScript | Comentario |
| --- | --- | --- |
| `guardar_documento` | `guardarDocumento` | Saca del texto los números de procedimiento y los NIF al guardar. Aquí recibe un objeto con nombres. |
| `obtener_documento` | `obtenerDocumento` | `null` si no existe o el id no es un uuid. |
| `buscar_expedientes` | `buscarExpedientes` | Filtro de grupos del documento en el `WHERE`, exactos primero y luego similitud coseno. |
| `describir_expedientes` | `describirExpedientes` | Con `None` o `null` en los grupos no se filtra. |
| `archivar` | `archivar` | Con `SELECT ... FOR UPDATE` en una transacción. Python usa `conexion.transaction()`; aquí, `BEGIN`, `COMMIT` y `ROLLBACK` a mano. |
| `insertar_expediente` | `insertarExpediente` | Solo para datos de demostración y tests. |
| `DocumentoYaArchivado` | `DocumentoYaArchivado` | Se traduce a `ya_archivado_en_otro_expediente`. |
| `normalizar_nif`, `_nifs_de_partes`, `_candidato`, `_literal_vector`, `_uuid` | `normalizarNif`, `nifsDePartes`, `candidato`, `literalVector`, `uuidValido` | Ayudas del repositorio. |
| `extraer_texto` | `extraerTexto` | Mismos errores: `no_es_pdf` y `sin_texto`. |
| `extraer_numeros_procedimiento`, `extraer_nifs` | `extraerNumerosProcedimiento`, `extraerNifs` | Los mismos resultados con cifras ASCII (el `\d` de Python también acepta otras cifras Unicode, como `２１４/２０２６`; el de JavaScript, no); la expresión regular imita el `\b` Unicode de Python con `\p{L}`, `\p{N}` y «_». |
| `embeber`, `_vector_ollama`, `_vector_azure` | `crearEmbebedor`, `embebedorOllama`, `embebedorAzure` | 768 dimensiones; prefijo `search_query: ` solo con Ollama. |
| `crear_proveedor_token` | `proveedorTokenEntra` | Credencial de identidad gestionada si hay client id, y la de por defecto si no. |
| `obtener_ajustes` | `leerAjustes` | Las mismas variables y los mismos valores por defecto. |
| `comprobar_config_azure` | `comprobarConfigAzure` | Con `PROVEEDOR_IA=azure`, no se arranca si hay `AZURE_OPENAI_API_KEY` o `AZURE_OPENAI_AD_TOKEN`. |
| `nuevo_pool`, `crear_pool` | `crearPool` | Aquí cada conexión nueva registra el tipo `vector`. |
| `cerrojo_de_arranque` | `conCerrojoDeArranque` | `pg_try_advisory_lock` en bucle con pausas, con la misma clave `73_102_026`, 60 s de plazo y 200 ms de pausa. |
| `aplicar_esquema`, `preparar_esquema` | `aplicarEsquema` | Aquí solo se aplica `sql/gestor.sql` (o la ruta de `ESQUEMA_SQL`). |

## Las diferencias que quedan

El objetivo es que las dos implementaciones acepten y rechacen lo mismo. Donde difieren, la de TypeScript es más estricta o solo cambia un texto que ningún cliente del sistema lee; la excepción es la configuración de Azure, donde no pide el despliegue de chat, que el gestor no usa. Todas están comprobadas en el código de los dos repositorios.

| Dónde | Python | TypeScript |
| --- | --- | --- |
| Caducidad (`exp`) en `/mcp` | `verify_token` no rellena `expires_at`, así que el SDK no la mira: vale el margen de 60 s del validador. | `verificador` devuelve `expiresAt: identidad.expira` y `requireBearerAuth` rechaza el token en cuanto pasa `exp`, sin margen. En `/bandeja` los dos aplican el margen. |
| Excepción inesperada en una herramienta | El cliente recibe «Error executing tool …» y el SDK escribe la traza en el log. | `herramienta` la convierte en `error_interno`; en el log queda solo el tipo (`registro.aviso`). |
| Cabecera `Authorization` en `/mcp` | Todo lo que va tras «Bearer » es el token. | `cabeceraBearerEstricta` exige `Bearer <token>` sin más espacios y da 401 antes de validar; sin ella, `requireBearerAuth` descartaría lo que sobra. |
| Textos de error HTTP | `error_description` del 401 y cuerpos de 400, 404 y 500 de FastAPI y Starlette. | Los del SDK de TypeScript, Express y `errorInesperado` (`{"detail": "Internal Server Error"}`). Los códigos de estado de esos errores son los mismos. |
| Formulario no válido en `/bandeja` | Lo resuelve Starlette. | `leerFormulario` responde 400 «Formulario no válido» si el multipart está mal formado o supera un límite que no es el de tamaño. |
| Comprobación de Azure | `comprobar_config_azure` se llama al arrancar y en cada `_vector_azure`, y además exige el endpoint y los despliegues de chat y de embeddings. | `comprobarConfigAzure` se llama solo al arrancar (`arrancar`) y solo mira las claves; el endpoint y el despliegue de embeddings los exige `crearEmbebedor` al crear la app, y el de chat no se pide. |
| Extracción del PDF | `pypdf`, en un hilo (`asyncio.to_thread`) para no bloquear el bucle. | `unpdf`, con una API asíncrona pero en el mismo proceso y sin plazo: no hay hilo aparte. No es el mismo extractor: la paridad se comprueba con los 12 PDF de demostración, no con cualquier PDF. |
| Esquema que aplica al arrancar | Todo `001_esquema.sql`, con el esquema `app` incluido. | Solo `sql/gestor.sql`. En local, la API y el worker aplican el resto. |
| Embeddings | Prefijo `search_document: ` y `search_query: ` (indexar y buscar). | Solo calcula consultas: el prefijo es `search_query: ` (con Azure, ninguno). |
| Montaje del MCP | `app.mount("/", app_mcp)`, al final de las rutas. | Una ruta explícita `/mcp` y los metadatos del recurso protegido en la ruta que corresponde a su URL. |
| Sesión MCP | La del SDK por defecto: con sesión (`Mcp-Session-Id`) y respuestas en flujo de eventos. | Sin sesión y con respuesta JSON; `GET` y `DELETE` sobre `/mcp` dan 405 ([ADR 0002](adr/0002-mcp-sin-sesion.md)). El cliente de Python abre una conexión por llamada, así que no depende de la sesión. |
| Forma del id de documento | `uuid.UUID` admite también el uuid sin guiones, entre llaves o con `urn:uuid:`. | `uuidValido` solo admite la forma con guiones; las demás se tratan como un documento inexistente. |

Del mismo contrato se queda fuera de este resumen lo que no cambia: el esquema `gestor`, las constantes del cerrojo de arranque, los códigos de estado de la bandeja, los textos `permiso_denegado`, `documento_no_encontrado` y `ya_archivado_en_otro_expediente`, y las reglas de permisos de las herramientas. El ADR [0005](adr/0005-unpdf-con-paridad-comprobada.md) recoge lo de `unpdf`; las limitaciones, en [Decisiones, limitaciones y siguientes pasos](12-decisiones-y-limitaciones.md).

## Qué se cambia en los dos repositorios cuando cambia el contrato

Como hay dos implementaciones, un cambio del contrato no está terminado hasta que está en las dos. La prueba de interoperabilidad (ver [Calidad, tests y CI](10-calidad-tests-y-ci.md)) es lo que avisa de que se han separado, pero nada obliga a ejecutarla.

```mermaid
flowchart TD
    cambio["Cambia el contrato"] --> q{"¿Qué cambia?"}
    q -->|"Una herramienta MCP:<br/>nombre, argumentos o salida"| mcp["servidor_mcp.py y src/mcp/servidor-mcp.ts<br/>ClienteGestorMCP y modelos del agente"]
    q -->|"POST /bandeja:<br/>campos, códigos o mensajes"| ban["gestor/app.py y src/bandeja.ts<br/>_enviar_a_bandeja de la API"]
    q -->|"Reglas del token"| tok["tokens_entra.py y src/identidad/validador.ts"]
    q -->|"Tablas del esquema gestor"| sql["001_esquema.sql y sql/gestor.sql"]
    q -->|"Variable de entorno"| cfg["config.py y src/config.ts"]
    q -->|"Extractores o texto del PDF"| ext["extractores.py y texto.py<br/>y src/dominio, con paridad-pdf.json regenerado"]
    mcp --> tests
    ban --> tests
    tok --> tests
    sql --> tests
    cfg --> tests
    ext --> tests["Tests de los dos repositorios<br/>y make tests-ts"]
```

| Si cambia… | En `expedientes-ia` | En este repositorio |
| --- | --- | --- |
| Una herramienta MCP (nombre, argumentos, salida o permisos) | `gestor/servidor_mcp.py`, el `ClienteGestorMCP` de `agente/cliente_gestor.py` y los modelos de `agente/modelos.py`. | `src/mcp/servidor-mcp.ts`, `src/mcp/llamante.ts` y `src/dominio/modelos.ts`; los tests de `src/mcp/permisos.test.ts`, incluido el del contrato. |
| `POST /bandeja` (campos, códigos de estado o mensajes) | `gestor/app.py` y `_enviar_a_bandeja` de `api/app.py`. | `src/bandeja.ts` (`MENSAJES_422` incluido) y `src/bandeja.test.ts`. |
| Las reglas de validación del token | `identidad/tokens_entra.py` y su test. | `src/identidad/validador.ts` y `src/identidad/validador.test.ts`. |
| El esquema `gestor` | `backend/sql/001_esquema.sql`. | `sql/gestor.sql`: el mismo SQL, idempotente. Si no, el gestor arrancaría sobre una base nueva con un esquema distinto. |
| Una variable de entorno o un valor por defecto | `config.py`. | `src/config.ts` y `src/config.test.ts`. |
| Los extractores o la extracción del texto | `agente/extractores.py` y `gestor/texto.py`. | `src/dominio/extractores.ts` y `texto.ts`; hay que copiar los PDF a `pruebas/pdf/` si cambian y volver a ejecutar `generar_paridad.py` desde `expedientes-ia` para regenerar `pruebas/paridad-pdf.json`. |
| La clave o el plazo del cerrojo de arranque | `db.py`. | `src/db.ts`: tiene que ser la misma clave, porque en local comparten base. |

Después de cualquier cambio, lo mínimo es la puerta de este repositorio (`npm run puerta`), las pruebas de Python y `make tests-ts` desde `expedientes-ia`.

> [!WARNING]
> `docker-compose.ts.yml` y `make tests-ts` de `expedientes-ia` esperan este repositorio en la carpeta hermana `../expedientes-gestor-ts` (o en la ruta de `GESTOR_TS_DIR` para la prueba). Un cambio de contrato solo en uno de los dos no lo detecta ninguna CI.

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`src/app.ts`](../src/app.ts) | `crearApp`: rutas, `cabeceraBearerEstricta`, `requireBearerAuth`, el transporte sin sesión y `errorInesperado`. |
| [`src/bandeja.ts`](../src/bandeja.ts) | `manejadorBandeja`, `nombreSeguro` y `MENSAJES_422`. |
| [`src/mcp/servidor-mcp.ts`](../src/mcp/servidor-mcp.ts) | Las cuatro herramientas con sus esquemas de zod. |
| [`src/mcp/llamante.ts`](../src/mcp/llamante.ts) | El `Llamante` y `llamanteDe`. |
| [`src/identidad/validador.ts`](../src/identidad/validador.ts) | `ValidadorEntra` y `verificarTokenGestor`. |
| [`src/dominio/repositorio.ts`](../src/dominio/repositorio.ts) | El SQL parametrizado. |
| [`src/dominio/texto.ts`](../src/dominio/texto.ts), [`extractores.ts`](../src/dominio/extractores.ts) y [`embeddings.ts`](../src/dominio/embeddings.ts) | Texto del PDF, extractores y embeddings. |
| [`src/config.ts`](../src/config.ts) y [`src/db.ts`](../src/db.ts) | Ajustes, pool, cerrojo de arranque y esquema. |
| [`sql/gestor.sql`](../sql/gestor.sql) | El esquema `gestor`. |

<!-- navegacion -->

---

[← 10. Calidad, tests y CI](10-calidad-tests-y-ci.md) · [Índice](README.md) · [12. Decisiones, limitaciones y siguientes pasos →](12-decisiones-y-limitaciones.md)
