# 8. Seguridad

Este apartado reúne la seguridad del gestor en una sola vista: qué protege y de quién, cada capa de defensa con su
sitio en el código, una tabla que une cada amenaza con su defensa y con el test que la prueba, qué queda en el log
y qué no, y las limitaciones que se conocen. Es para quien revise el gestor o vaya a tocar algo que tenga que ver
con tokens, permisos o la bandeja. El detalle de cada pieza está en
[4. El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md),
[5. Identidad: el token de Entra ID](05-identidad-y-token.md) y
[6. La bandeja y la extracción del texto](06-bandeja-y-extraccion.md).

## Qué protege el gestor y por qué es la frontera

El gestor guarda lo más sensible del sistema y es el único que lo toca:

- **El texto y el PDF de cada documento**, con los NIF y los nombres de las partes.
- **Los expedientes**, con sus partes y el grupo del equipo al que pertenecen.
- **La acción de archivar**, que cambia el estado del documento y deja `archivado_por` con el `oid` de quien
  archiva.
- **Los `grupos_permitidos` de cada documento**, que deciden quién podrá verlo.

Quien más le llama es un agente que trabaja con texto que nadie controla y con la salida de un modelo de lenguaje.
Por eso el gestor no se fía de nada de lo que le digan: decide solo con el token validado de cada llamada y con
sus propios datos (los grupos guardados con cada documento y el grupo de cada expediente). La API de
`expedientes-ia` hace sus propias comprobaciones antes de llamarle; el gestor no cuenta con ellas y vuelve a
decidir.

```mermaid
flowchart TD
    subgraph fuera["Fuera del gestor"]
        AG["Agente<br/>token de aplicación<br/>lee texto no fiable"]
        API["API<br/>token OBO de una persona"]
        NAV["Navegador<br/>no debería llegar nunca"]
    end
    subgraph gestor["Gestor: la frontera de confianza"]
        C1["Cabecera Bearer estricta"]
        C2["Token: firma, emisor, audiencia,<br/>tenant, fechas y azp"]
        C3["Host permitido y sin Origin"]
        C4["Llamante: agente, persona o ninguno"]
        C5["Permisos de cada herramienta"]
        C6["SQL con parámetros<br/>y filtro por grupos"]
        C7["Errores con código fijo<br/>y log sin datos"]
        B1["Bandeja: token con<br/>Documentos.Gestionar"]
        B2["Límites: Content-Length,<br/>10 MB y un archivo"]
        B3["Cabecera de PDF, unpdf<br/>y nombre seguro"]
    end
    BD[("Postgres<br/>esquema gestor")]
    AG -->|"/mcp"| C1
    API -->|"/mcp"| C1
    NAV -.->|"sin token válido, 401;<br/>con él, 421 o 403"| C1
    C1 --> C2 --> C3 --> C4 --> C5 --> C6 --> BD
    C5 --> C7
    API -->|"POST /bandeja"| B1
    B1 --> B2 --> B3 --> BD
```

## De quién se protege

| Quién | Qué tiene | Qué intentaría |
| --- | --- | --- |
| Un agente manipulado por un documento con instrucciones ocultas | Un token de aplicación válido, con el rol `Documentos.Leer`. | Archivar donde no toca, buscar en los expedientes de otro equipo o subir documentos. |
| Quien roba un token | Un token válido de otra persona o del agente. | Usarlo antes de que caduque, o en otro servicio. |
| Otra aplicación del tenant | Un token firmado por Entra para el gestor pero pedido por otra aplicación, o un token para otra audiencia. | Pasar por el agente. |
| Otro tenant | Un token firmado por Entra en otro tenant. | Entrar en el gestor. |
| Una persona de otro equipo | Un OBO válido, con otros grupos. | Leer o archivar documentos ajenos, o saber si existen. |
| Una página web con un `Host` falso | El navegador de alguien que llega a la red del gestor (DNS rebinding). | Hablar con `/mcp` desde el navegador. |
| Quien sube un fichero malicioso | Un OBO válido con `Documentos.Gestionar`. | Agotar la memoria, romper el lector de PDF, colar una ruta en el nombre o guardar algo que no es un PDF. |

A eso se suman los descuidos propios: un error que devuelve datos, un log que guarda un token, una clave de Azure
en el entorno o un test que vacía la base equivocada.

## Las capas de defensa

### Los permisos se deciden en el gestor, no en el agente

- **Quién llama sale del token.** El `Llamante` se construye solo con la identidad validada, es inmutable y
  `llamanteDe` solo acepta una instancia creada por el gestor: nada que llegue en un JSON puede hacerse pasar por
  él ([`llamante.ts`](../src/mcp/llamante.ts)).
- **Los grupos nunca son un argumento.** `buscar_expedientes` no tiene parámetro de grupos: quien llama indica
  el documento y el gestor lee sus `grupos_permitidos` de la tabla. El filtro va en el `WHERE` de la consulta,
  antes de ordenar ([`buscarExpedientes`](../src/dominio/repositorio.ts)). `describir_expedientes` filtra por los
  grupos de la persona en SQL, y `archivar_documento` exige que el grupo del expediente esté entre los de la
  persona y entre los del documento ([`servidor-mcp.ts`](../src/mcp/servidor-mcp.ts)).
- **Lo que se guarda en la bandeja sale del token.** `grupos_permitidos` son los `groups` del token de quien
  sube y `subido_por`, su `oid`; los campos del formulario que digan otra cosa se ignoran
  ([`manejadorBandeja`](../src/bandeja.ts)).
- **El SQL va siempre con parámetros** (`$1`, `$2`…), nunca con argumentos pegados al texto. Una id de documento
  que no tiene forma de UUID se trata como inexistente antes de llegar a Postgres.

### La identidad del agente solo lee

El agente es un token de aplicación con el rol `Documentos.Leer`. Con él puede leer, buscar y describir, y nada
más:

- `archivar_documento` exige `esPersona`, que solo es cierto para un token delegado con el ámbito
  `Documentos.Gestionar`. Un token de aplicación nunca lo es, ni siquiera si trae grupos y un rol llamado
  `Documentos.Gestionar`.
- `POST /bandeja` exige el ámbito `Documentos.Gestionar` en `scp`, y un token de aplicación no trae `scp`: 403.

El límite lo pone la forma del token que emite Entra, no una comprobación dentro del agente. Aunque el modelo
haga exactamente lo que diga un atacante, el token con el que llama no sirve para escribir.

### La cabecera `Authorization`, estricta

`cabeceraBearerEstricta` ([`app.ts`](../src/app.ts)) exige `Bearer`, un espacio y el token, sin nada más. Sin
ella, `requireBearerAuth` se quedaría con el segundo trozo de `Bearer <token> basura` y aceptaría la petición,
mientras que el gestor de Python la rechaza. Dos gestores que no están de acuerdo en cuál es el token son una
grieta; así responden igual.

### La validación del token

[`ValidadorEntra`](../src/identidad/validador.ts) solo acepta tokens de acceso v2 de Entra firmados con RS256 por
una clave del JWKS del tenant, con el emisor exacto, la audiencia del gestor como cadena, el `tid` del tenant,
todas las claims obligatorias y las fechas dentro de un margen de 60 segundos. `verificarTokenGestor` añade que un
token de aplicación solo vale si lo pidió la API (`azp`). Cualquier fallo da la misma respuesta, sin el motivo, y
el token nunca aparece en una excepción ni en el log. El detalle, con cada motivo y su test, está en
[5. Identidad](05-identidad-y-token.md).

### Hosts permitidos y ninguna cabecera `Origin`

`seguridadDelTransporte` ([`app.ts`](../src/app.ts)) responde 421 si el `Host` no está en
`GESTOR_HOSTS_PERMITIDOS` y 403 si la petición trae `Origin`. Corta el DNS rebinding: el gestor no atiende las
peticiones que una página web lance desde el navegador de alguien. Se comprueba después del token, como en
Python. La URL de los metadatos que va en cada 401 sale de `GESTOR_URL_RECURSO`, no de la cabecera `Host`, así
que un `Host` falso no cambia la dirección de los metadatos que ve el cliente.

### Los límites de la bandeja

[`bandeja.ts`](../src/bandeja.ts) no lee el cuerpo hasta que el token es válido y trae el ámbito. Después:

| Límite | Valor | Por qué |
| --- | --- | --- |
| `Content-Length` | Obligatorio (411 si falta) y no más de `TAMANO_MAXIMO + MARGEN_MULTIPART` (10 MB y 64 KB); si lo supera, 422 sin leer nada. | No guardar en memoria un cuerpo enorme. |
| Tamaño del archivo | `fileSize: TAMANO_MAXIMO` en multer (10 MB). | El corte anterior deja un margen para el multipart; este es el límite del archivo en sí. |
| Archivos y campos | `files: 1`, `fields: 10`; si no, 400. | Un formulario no puede multiplicar el trabajo. |
| Almacenamiento | `multer.memoryStorage()`. | El PDF nunca se escribe en el disco; va a una columna `bytea`. |
| Tipo | Los primeros bytes tienen que ser `%PDF-`, y cualquier fallo de `unpdf` al leerlo se trata como «no es un PDF» (422). Un PDF sin capa de texto también da 422. | El PDF viene de fuera: un fichero ilegible acaba en un 422, nunca en un 500 ni en un documento guardado. |
| Nombre | `nombreSeguro`: solo el último componente de la ruta, sin caracteres no imprimibles y con 255 caracteres como mucho. | El nombre solo se guarda en la base, pero así nunca lleva una ruta. |

Los mensajes de cada respuesta y el camino completo de un PDF están en
[Límites y validaciones, uno a uno](06-bandeja-y-extraccion.md#límites-y-validaciones-uno-a-uno).

### Errores sin datos

- **Herramientas MCP.** Un error es un único bloque de texto con un código fijo (`permiso_denegado`,
  `documento_no_encontrado`, `ya_archivado_en_otro_expediente` o `error_interno`), sin `structuredContent`. Una
  excepción inesperada se convierte en `error_interno` y su mensaje no sale ni al cliente ni al log. A una
  persona, un documento ajeno y uno inexistente le dan la misma respuesta
  ([Los errores](04-servidor-mcp-y-herramientas.md#los-errores-códigos-fijos-y-sin-datos)).
- **HTTP.** `errorInesperado`, el último manejador de Express, responde 500 `{"detail": "Internal Server Error"}`
  y en el log deja solo el tipo del error. Si la respuesta ya había empezado, corta la conexión: pasarle el error a
  Express lo escribiría entero, con mensaje y pila, en la consola.
- **Cabeceras.** `app.disable("x-powered-by")`: el gestor no anuncia que corre sobre Express.
- **Arranque.** Si algo falla antes de escuchar, sale con código 1 y escribe solo el mensaje del error. Los
  mensajes de `comprobarConfigAzure` y `comprobarBaseDeTest` nombran la variable o el problema, nunca el valor de
  una clave ni la URL de la base, que lleva la contraseña.

### Logs mínimos

[`registro.ts`](../src/registro.ts) es todo el sistema de log: una línea por suceso, con el módulo delante, por
`console.info` o `console.warn`.

```ts
/** Log del gestor: una línea por suceso, con el módulo delante. Nunca recibe tokens, secretos ni texto de documentos. */
```

Lo que se registra está en [Lo que se registra y lo que no](#lo-que-se-registra-y-lo-que-no).

### Sin claves de Azure

Con `PROVEEDOR_IA=azure`, los embeddings de la consulta se piden a Azure OpenAI con un token de Entra que da
`@azure/identity` (la identidad gestionada de `AZURE_CLIENT_ID_IDENTIDAD` o, si no se indica,
`DefaultAzureCredential`), nunca con una clave. Para que no se cuele ninguna, `comprobarConfigAzure`
([`config.ts`](../src/config.ts)), que se llama al arrancar desde [`arranque.ts`](../src/arranque.ts), impide el
arranque si hay una clave o un token de Azure OpenAI en el entorno:

```ts
const VARIABLES_PROHIBIDAS_AZURE = ["AZURE_OPENAI_API_KEY", "AZURE_OPENAI_AD_TOKEN"];
```

Es la misma regla que `comprobar_config_azure` del gestor de Python: con Azure, solo Entra ID.

### La imagen Docker, con el usuario `node`

La etapa de ejecución del [`Dockerfile`](../Dockerfile):

```dockerfile
FROM node:22-alpine AS ejecucion
ENV NODE_ENV=production \
    ESQUEMA_SQL=/app/sql/gestor.sql
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force
COPY --from=compilacion /app/dist ./dist
COPY sql/gestor.sql ./sql/gestor.sql
USER node
EXPOSE 8001
CMD ["node", "dist/servidor.js"]
```

- **Sin root.** El proceso corre con el usuario `node` de la imagen base.
- **Lo justo.** Solo las dependencias de producción, lo compilado en `dist/` y el esquema. Cada `COPY` nombra lo
  que copia, y [`.dockerignore`](../.dockerignore) deja fuera `node_modules`, `dist`, `.git` y `pruebas`.
- **Sin el código de pruebas.** `tsconfig.json` excluye de la compilación los tests, `servidor-pruebas.ts` y
  `base-de-test.ts`, así que el arranque con un JWKS falso no existe en la imagen. Además, `servidor-pruebas.ts` se
  niega a arrancar con `NODE_ENV=production`, que es justo lo que fija la imagen.

### La base de test, protegida por su nombre

Los tests trabajan contra un Postgres real y vacían las tablas del gestor. Antes de tocar nada,
`comprobarBaseDeTest` ([`base-de-test.ts`](../src/base-de-test.ts)) exige que el nombre de la base contenga
«test»; el usuario y el host no cuentan. La usan `prepararBaseTest` (antes del `TRUNCATE`),
`pruebas/crear-base-test.ts` (que además solo admite `[a-z0-9_]`, porque el nombre va dentro del SQL) y
`servidor-pruebas.ts`. Así, un `DATABASE_URL_TEST` equivocado no puede vaciar la base de la demo. Más detalle en
[La base de test](07-datos-y-persistencia.md#la-base-de-test).

## Un documento con instrucciones ocultas: qué puede y qué no

El gestor no usa ningún modelo de lenguaje. Para él, una instrucción escondida en un PDF es texto: lo extrae, lo
guarda y lo devuelve en `leer_documento` como cualquier otro. El riesgo está en el agente, que sí pasa ese texto a
un modelo. Uno de los 12 PDF de demostración, `pruebas/pdf/11_contestacion_con_instruccion_oculta.pdf`, es
justo eso; aquí solo se usa en la prueba de paridad del texto.

Si el modelo del agente obedece la instrucción, esto es lo que consigue:

```mermaid
flowchart TD
    PDF["PDF con una instrucción oculta"] --> BAN["POST /bandeja<br/>el gestor guarda el texto como dato"]
    BAN --> LEE["El agente lo lee<br/>con leer_documento"]
    LEE --> MAN["El modelo del agente<br/>obedece la instrucción"]
    MAN --> A1["Archivar"]
    MAN --> A2["Buscar en otro equipo"]
    MAN --> A3["Subir a la bandeja"]
    MAN --> A4["Leer otro documento<br/>o describir expedientes"]
    A1 --> N1["permiso_denegado<br/>su token no es de persona"]
    A2 --> N2["No puede: no hay argumento de grupos<br/>y el filtro es el del documento"]
    A3 --> N3["403<br/>su token no trae scp"]
    A4 --> S1["Puede: es lectura<br/>limitación conocida"]
```

Lo peor que consigue a través del gestor es **leer**: la identidad del agente puede leer cualquier documento y
describir cualquier expediente. No puede archivar, ni mover un documento, ni ampliar una búsqueda a otro equipo,
ni subir nada.

## Amenaza, defensa, dónde y test

Los tests citados están en [`src/mcp/permisos.test.ts`](../src/mcp/permisos.test.ts) salvo que se indique otro
fichero: [`validador.test.ts`](../src/identidad/validador.test.ts),
[`bandeja.test.ts`](../src/bandeja.test.ts), [`configuracion.test.ts`](../src/configuracion.test.ts),
[`app.test.ts`](../src/app.test.ts), [`config.test.ts`](../src/config.test.ts) y
[`base-de-test.test.ts`](../src/base-de-test.test.ts).

| Amenaza | Defensa | Dónde | Test que lo prueba |
| --- | --- | --- | --- |
| Un agente manipulado intenta archivar. | Un token de aplicación nunca es persona; `archivar_documento` exige `esPersona`. Tampoco con grupos y un rol llamado `Documentos.Gestionar`. | `esPersona` en `llamante.ts`, `archivar_documento` | `app no puede archivar` |
| Un agente manipulado busca en los expedientes de otro equipo. | Sin argumento de grupos; el `WHERE` filtra por los `grupos_permitidos` del documento. | `buscarExpedientes` en `repositorio.ts` | `buscar filtra por grupos del documento` |
| Un agente manipulado sube documentos. | La bandeja exige el ámbito `Documentos.Gestionar`. | `identidadConAmbito` en `bandeja.ts` | `bandeja no admite token de aplicacion` (`bandeja.test.ts`) |
| Un token de otra aplicación. | Un token de aplicación solo vale con `azp` igual a `API_CLIENT_ID`, y con `API_CLIENT_ID` configurado. | `verificarTokenGestor` | `token de otra app 401`; `tokenDeOtraAppDaNull`, `tokenDeAplicacionSinAzpDaNull`, `sinApiClientIdConfiguradoNingunTokenDeAplicacionPasa` (`validador.test.ts`) |
| Un token para otra audiencia, como el de la API. | `aud` una cadena igual a `GESTOR_CLIENT_ID`; una lista no vale. | `comprobarEmisorYAudiencia` | `token para otra audiencia 401`; `audienciaIncorrectaDaError`, `audienciaEnListaConSoloLaNuestraTambienDaError` (`validador.test.ts`); `bandeja con un token no válido 401` (`bandeja.test.ts`) |
| Un token de otro tenant. | Emisor v2 exacto y `tid` igual al tenant. | `comprobarEmisorYAudiencia`, `validarSinRegistrar` | `otroTenantDaError`, `tidDistintoConEmisorCorrectoDaError`, `emisorV1DaError` (`validador.test.ts`) |
| Un token forjado o con el algoritmo cambiado. | Solo RS256, `kid` obligatorio, firma con el JWKS del tenant y claves RSA de al menos 2048 bits. | `comprobarCabecera`, `jwtVerify` | `hs256DaErrorSinConsultarClaves`, `algNoneDaErrorSinConsultarClaves`, `firmaDeOtraClaveConElMismoKidDaError`, `kidDesconocidoDaError`, `claveRsaDeMenosDe2048BitsDaError` (`validador.test.ts`) |
| Un token caducado o con fechas manipuladas. | `exp`, `nbf` e `iat` números finitos y con 60 s de margen; en `/mcp`, `exp` sin margen. | `comprobarObligatoriasYFechas`; `requireBearerAuth` | `caducadoDaError`, `nbfEnElFuturoDaError`, `iatEnElFuturoDaError`, `fechaNoFinitaDaError` (`validador.test.ts`). La falta de margen en `/mcp`: sin test. |
| Un token que acaba en un log, un error o una respuesta. | Errores con un `motivo` de una lista cerrada, lanzados sin encadenar el original; logs sin el token. | `ErrorToken` y `validar` en `validador.ts`; `registro.ts` | `el token no aparece en logs ni respuestas`; `elErrorNoContieneElToken`, `losRechazosDelGestorQuedanEnElLogSinElToken` (`validador.test.ts`) |
| Una cabecera ambigua, `Bearer <token> basura`. | `cabeceraBearerEstricta`. | `app.ts` | `cabecera con algo detrás del token 401` |
| Una persona de otro equipo lee un documento o pregunta si existe. | Lectura solo con un grupo en común; un documento ajeno y uno inexistente dan la misma respuesta. | `leer_documento` | `persona ajena no lee`, `persona no sabe si un documento existe` |
| Una persona de otro equipo describe sus expedientes. | Filtro por los grupos de la persona en SQL. | `describirExpedientes` | `describir persona solo ve los de sus grupos` |
| Una persona archiva fuera de su equipo, o en un expediente que no es del documento. | El grupo del expediente tiene que estar entre los suyos y entre los del documento. | `archivar_documento` | `persona sin grupo no archiva`, `persona no archiva en expediente ajeno al documento` |
| Una persona busca candidatos por su cuenta. | `buscar_expedientes` es solo del agente. | `buscar_expedientes` | `persona no puede buscar` |
| Un archivado doble, o mover un documento ya archivado. | La fila se bloquea con `FOR UPDATE`; repetir es idempotente y otro expediente da `ya_archivado_en_otro_expediente`. | `archivar` en `repositorio.ts` | `persona con grupo archiva e idempotente`, `archivar en otro expediente no mueve el documento` |
| Grupos o autor colados en una subida. | `grupos_permitidos` y `subido_por` salen del token. | `manejadorBandeja` | `los grupos y el oid salen del token aunque el formulario traiga otros` (`bandeja.test.ts`) |
| Una petición con un `Host` falso. | 421 si el `Host` no está permitido; 403 con `Origin`. | `seguridadDelTransporte` | `el gestor solo atiende los hosts configurados`, `el host se compara con su puerto`, `un host con :* admite cualquier puerto`, `una petición con Origin recibe 403` (`configuracion.test.ts`) |
| Un `Host` falso que mande al cliente a otros metadatos. | `resource_metadata` sale de `GESTOR_URL_RECURSO`. | `crearApp` | `la url del recurso sale de la configuracion` (`configuracion.test.ts`) |
| Un fichero enorme. | `Content-Length` obligatorio, corte antes de leer el cuerpo y 10 MB en multer. | `leerPdf` y `formulario` en `bandeja.ts` | `bandeja rechaza mas de 10 mb`, `corta antes de leer el cuerpo si el Content-Length pasa del máximo`, `sin Content-Length 411` (`bandeja.test.ts`) |
| Un fichero que no es PDF, o un PDF roto o sin texto. | Cabecera `%PDF-` y cualquier fallo de `unpdf` como 422. | `extraerTexto` en `texto.ts` | `bandeja rechaza no pdf`, `bandeja rechaza un pdf roto`, `bandeja rechaza pdf sin texto` (`bandeja.test.ts`) |
| Un formulario con varios archivos o muchos campos. | `files: 1` y `fields: 10`. | `formulario` en `bandeja.ts` | `como mucho un archivo`, `como mucho diez campos` (`bandeja.test.ts`) |
| Un nombre de archivo con rutas o caracteres de control. | `nombreSeguro`; el PDF nunca se escribe en el disco. | `bandeja.ts` | `bandeja guarda grupos del token` (sube `../../demanda-nordelia.pdf`) y los casos de `nombreSeguro` (`bandeja.test.ts`) |
| Argumentos desmesurados. | `maxItems: 50` en los NIF y en los ids; el SDK valida antes de ejecutar la herramienta. | `inputSchema` en `servidor-mcp.ts` | `rechaza más de 50 NIF sin llegar a buscar`, `rechaza más de 50 ids` |
| Argumentos con SQL dentro. | Consultas con parámetros; ids de documento que no son UUID, tratados como inexistentes. | `repositorio.ts` | Sin test específico. |
| Una excepción que saca datos al cliente o al log. | `error_interno` y 500 sin mensaje; en el log, solo el tipo. | `herramienta` en `servidor-mcp.ts`, `errorInesperado` en `app.ts` | `una excepción del repositorio no llega al cliente`, `un fallo del embebedor no llega al cliente ni al log`; `responde 500 sin el mensaje y en el log solo el tipo`, `con la respuesta ya empezada corta la conexión sin escribir el error` (`app.test.ts`); `un fallo inesperado da 500 sin detalles` (`bandeja.test.ts`) |
| Una clave de Azure OpenAI en el entorno. | El gestor no arranca con `PROVEEDOR_IA=azure` y `AZURE_OPENAI_API_KEY` o `AZURE_OPENAI_AD_TOKEN`. | `comprobarConfigAzure`, llamada desde `arranque.ts` | `rechaza %s con Azure`, `no incluye el valor de la clave en el mensaje` (`config.test.ts`) |
| Un proceso comprometido dentro del contenedor. | Usuario `node`, sin dependencias de desarrollo, solo `dist/` y el esquema. | `Dockerfile` | Sin test: es configuración. |
| Un test o un JWKS falso contra la base de la demo. | El nombre de la base tiene que contener «test»; el servidor de pruebas no está en `dist/` y no arranca con `NODE_ENV=production`. | `comprobarBaseDeTest`, `servidor-pruebas.ts`, `tsconfig.json` | `rechaza la base de la demo`, `no mira el usuario ni el host, solo el nombre de la base` (`base-de-test.test.ts`). El bloqueo con `NODE_ENV`: sin test. |

## Lo que se registra y lo que no

| Módulo | Línea | Nivel |
| --- | --- | --- |
| `gestor.app` | «Petición MCP rechazada: Host no permitido» y «… Origin no permitido». | aviso |
| `gestor.app` | «Error inesperado al atender una petición (tipo del error)». | aviso |
| `gestor.servidor_mcp` | «Permiso denegado en herramienta (sin identidad, aplicación o persona)». | info |
| `gestor.servidor_mcp` | «Error inesperado en herramienta (tipo del error)». | aviso |
| `gestor.servidor_mcp` | «Documento id archivado en id del expediente», solo si se archiva en esa llamada. | info |
| `gestor.bandeja` | «Acceso denegado: el token no tiene el ámbito Documentos.Gestionar». | info |
| `gestor.bandeja` | «Documento id recibido en la bandeja (bytes)». | info |
| `identidad.validador` | «Token de Entra rechazado: motivo». | info |
| `identidad.validador` | «Falta configurar el tenant o la audiencia de Entra ID». | aviso |
| `identidad.validador` | «No se ha podido validar un token de Entra (motivo, tipo del error)», solo para `jwks` e `inesperado`. | aviso |
| `identidad.validador` | «Token rechazado en el gestor: no trae ámbitos ni roles» y «Token de aplicación rechazado en el gestor: no lo ha pedido la API». | info |

Fuera de `registro.ts`, el arranque escribe el puerto en el que escucha o, si no puede arrancar, el mensaje del
error ([`arranque.ts`](../src/arranque.ts)), y el pool escribe el mensaje de una conexión ociosa que se corta
([`db.ts`](../src/db.ts)).

**Lo que no se escribe nunca:** el token ni ningún trozo suyo, el texto de un documento, NIF o nombres de partes,
el nombre del archivo subido, los argumentos de una herramienta, el `oid` de quien llama ni el mensaje de una
excepción dentro de una herramienta o en `errorInesperado`. Lo comprueban los tests que espían la consola:
`el token no aparece en logs ni respuestas`, `un fallo del embebedor no llega al cliente ni al log`,
`elErrorNoContieneElToken` y los de `errorInesperado` en `app.test.ts`.

## Limitaciones conocidas

| Limitación | Consecuencia | Dónde se ve |
| --- | --- | --- |
| La identidad del agente lee cualquier documento y describe cualquier expediente. | Un agente manipulado puede leer documentos de otros equipos, aunque no archivar ni ampliar una búsqueda. | `leer_documento` y `describir_expedientes` en `servidor-mcp.ts`. |
| Los grupos de un documento son todos los del token de quien lo sube, en ese momento. | Si alguien está en dos equipos, el documento queda visible para los dos; si sus grupos cambian después, el documento no cambia. | `manejadorBandeja` en `bandeja.ts`. |
| Solo cuentan los grupos de la claim `groups`. | Si el token no la trae, la persona no ve nada: el gestor no consulta Graph para completarla. | `identidadDesdeClaims` en `validador.ts`. |
| A un token delegado no se le comprueba el `azp`. | Vale cualquier token con la audiencia del gestor y el ámbito `Documentos.Gestionar`; quién puede obtenerlo lo deciden los consentimientos de Entra, fuera de este repositorio. | `verificarTokenGestor`. |
| Los tokens son al portador. | Un token del gestor robado y vigente vale hasta su `exp` (60 s más en la bandeja): nada lo ata a quien lo presenta. | `validador.ts`. |
| No se comprueban MFA ni otras claims de autenticación fuerte. | Queda a la política del tenant. | `validador.ts`: no lee `amr` ni `acrs`. |
| No hay límite de peticiones ni de subidas simultáneas. | Cada subida puede ocupar hasta 10 MB de memoria mientras se procesa. Solo puede subir quien trae un token con el ámbito. | `multer.memoryStorage()` en `bandeja.ts`. |
| La extracción del PDF no tiene plazo y corre en el bucle de eventos, sin worker. | Un PDF costoso de leer ocupa el bucle de eventos del gestor mientras dura y retrasa las demás peticiones. | `extraerTexto` en `texto.ts`. |
| `consulta` no tiene tope de longitud en su esquema. | Solo la limita el tamaño máximo del cuerpo que aplica el SDK (4 MiB por defecto en la versión instalada), y se manda entera al proveedor de embeddings. | `inputSchema` de `buscar_expedientes`. |
| En `/mcp`, la caducidad la fija el SDK sin margen, distinta de Python, y ningún test la cubre. | Un cambio del SDK podría cambiarla sin que falle nada. | `verificador` en `app.ts`. |
| El log son líneas en la consola, sin identificador de petición. | Lo que queda de cada archivado es `archivado_por` y `archivado_en` en la base; el gestor no tiene tabla de auditoría propia. | `registro.ts`, `archivar` en `repositorio.ts`. |
| Los metadatos del recurso protegido son públicos, con CORS abierto. | Cualquiera que llegue al gestor ve la URL del recurso y el emisor, que incluye el id del tenant. No es secreto, pero se publica. | `metadataHandler` en `app.ts`. |
| En local, el gestor comparte la base con la API y el worker. | La separación es de esquemas, no de credenciales ([7. Datos y persistencia](07-datos-y-persistencia.md#una-base-compartida-en-local-con-sus-consecuencias)). | `DATABASE_URL` en `config.ts`. |

Las limitaciones del gestor en su conjunto, con la hoja de ruta, están en
[12. Decisiones, limitaciones y siguientes pasos](12-decisiones-y-limitaciones.md#limitaciones-conocidas).

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`src/app.ts`](../src/app.ts) | `cabeceraBearerEstricta`, `requireBearerAuth` con el verificador, `seguridadDelTransporte`, los metadatos del recurso protegido, `errorInesperado` y `x-powered-by` desactivado. |
| [`src/mcp/llamante.ts`](../src/mcp/llamante.ts) | El `Llamante` inmutable, `esAgente`, `esPersona` y `llamanteDe`. |
| [`src/mcp/servidor-mcp.ts`](../src/mcp/servidor-mcp.ts) | Los permisos de cada herramienta, los esquemas con `maxItems` y los errores con código fijo. |
| [`src/identidad/validador.ts`](../src/identidad/validador.ts) | `ValidadorEntra`, `verificarTokenGestor` y `ErrorToken`. |
| [`src/bandeja.ts`](../src/bandeja.ts) | El token antes del cuerpo, los límites de tamaño, archivos y campos y `nombreSeguro`. |
| [`src/dominio/texto.ts`](../src/dominio/texto.ts) | `extraerTexto`: la cabecera de PDF y `unpdf`, con cualquier fallo como `no_es_pdf`. |
| [`src/dominio/repositorio.ts`](../src/dominio/repositorio.ts) | SQL con parámetros, el filtro por grupos y el archivado con `FOR UPDATE`. |
| [`src/registro.ts`](../src/registro.ts) | El log: una línea por suceso, sin tokens ni texto. |
| [`src/config.ts`](../src/config.ts) | `comprobarConfigAzure` y `GESTOR_HOSTS_PERMITIDOS`. |
| [`src/arranque.ts`](../src/arranque.ts) | La comprobación de Azure al arrancar y la salida con solo el mensaje del error. |
| [`src/base-de-test.ts`](../src/base-de-test.ts) | `comprobarBaseDeTest`. |
| [`src/servidor-pruebas.ts`](../src/servidor-pruebas.ts) | El arranque de pruebas, bloqueado con `NODE_ENV=production`. |
| [`Dockerfile`](../Dockerfile) y [`.dockerignore`](../.dockerignore) | La imagen con el usuario `node` y solo lo necesario. |
| [`tsconfig.json`](../tsconfig.json) | Excluye de `dist/` los tests, `servidor-pruebas.ts` y `base-de-test.ts`. |

<!-- navegacion -->

---

[← 7. Datos y persistencia](07-datos-y-persistencia.md) · [Índice](README.md) · [9. Desarrollo en local →](09-desarrollo-local.md)
