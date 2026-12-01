# 4. El servidor MCP y las herramientas

Este apartado describe `/mcp`, la entrada por la que el agente y la API hablan con el gestor: cómo se monta el
servidor con el SDK oficial, qué barreras pasa cada petición antes de llegar a una herramienta, por qué no hay
sesión, qué recibe y qué devuelve cada una de las cuatro herramientas y cómo decide el gestor quién puede hacer
qué. Es para quien vaya a tocar una herramienta o un permiso, o a escribir un cliente. La validación del token
en sí está en [5. Identidad: el token de Entra ID](05-identidad-y-token.md); el modelo de amenazas, en
[8. Seguridad](08-seguridad.md).

## Qué hay en `/mcp`

El servidor se monta con `@modelcontextprotocol/sdk`, el SDK oficial de MCP para TypeScript, dentro de la misma
app de Express que `POST /bandeja` y `GET /salud` ([`crearApp`](../src/app.ts)). Se llama `gestor-documental`,
anuncia unas instrucciones fijas y registra cuatro herramientas:

```ts
export const NOMBRE_SERVIDOR = "gestor-documental";
export const INSTRUCCIONES =
  "Gestor documental: leer documentos de la bandeja, buscar y describir expedientes y archivar.";
```

| Ruta y método | Qué responde | Token |
| --- | --- | --- |
| `POST /mcp` | Mensajes JSON-RPC de MCP (`initialize`, `tools/list`, `tools/call`), con transporte Streamable HTTP sin sesión. | Sí: 401 si no vale. |
| `GET /mcp`, `DELETE /mcp` y cualquier otro método | 405 con `Allow: POST` y un error JSON-RPC «Method not allowed.» (`metodoNoPermitido`). Sin sesión no hay flujo de eventos que abrir ni sesión que cerrar. | Sí: sin token, 401 antes que el 405. |
| `GET /.well-known/oauth-protected-resource/mcp` | Los metadatos del recurso protegido (RFC 9728). | No. |

## Las barreras de cada petición

Antes de que una petición llegue a una herramienta pasa por tres funciones, en este orden. Están encadenadas en
`crearApp`:

```ts
  // Como en Python: primero el token (401) y después el Host y el Origin del transporte.
  app.all(
    RUTA_MCP,
    cabeceraBearerEstricta(urlMetadatos),
    requireBearerAuth({ verifier: verificador(validador, ajustes.apiClientId), resourceMetadataUrl: urlMetadatos }),
    seguridadDelTransporte(ajustes.gestorHostsPermitidos),
  );
  app.post(RUTA_MCP, manejadorMcp({ pool, embeber }));
  app.all(RUTA_MCP, metodoNoPermitido);
```

```mermaid
flowchart TD
    P["Petición a /mcp"] --> C{"cabeceraBearerEstricta<br/>¿Bearer, un espacio y un token?"}
    C -->|"no"| E401a["401 invalid_token<br/>con resource_metadata"]
    C -->|"sí, o sin cabecera"| R{"requireBearerAuth<br/>verificarTokenGestor"}
    R -->|"sin cabecera, token no válido<br/>o exp ya pasado"| E401b["401 invalid_token<br/>con resource_metadata"]
    R -->|"vale"| H{"seguridadDelTransporte<br/>¿Host permitido?"}
    H -->|"no"| E421["421 Invalid Host header"]
    H -->|"sí"| O{"¿Trae cabecera Origin?"}
    O -->|"sí"| E403["403 Invalid Origin header"]
    O -->|"no"| M{"¿Es POST?"}
    M -->|"no"| E405["405 Allow: POST"]
    M -->|"sí"| N["manejadorMcp<br/>servidor y transporte nuevos"]
    N --> T["La herramienta decide<br/>con el Llamante"]
```

Primero el token y después el `Host`: es el orden del gestor de Python. Por eso una petición sin token a un host
no permitido recibe 401 y no 421 (test `sin token en un host no permitido responde 401, como Python`, en
[`configuracion.test.ts`](../src/configuracion.test.ts)).

### `cabeceraBearerEstricta`: `Bearer`, un espacio y el token

`requireBearerAuth` parte la cabecera por los espacios, se queda con el segundo trozo y descarta el resto, así que
`Bearer <token> basura` pasaría con un token válido. El gestor de Python no lo acepta: para él todo lo que va
detrás de «Bearer » es el token. `cabeceraBearerEstricta` cierra esa diferencia antes de validar:

```ts
const CABECERA_BEARER = /^Bearer [^ ]+$/i;
```

- Si la cabecera no tiene esa forma, responde 401 con la misma respuesta que daría `requireBearerAuth` a una
  cabecera mal formada: `error="invalid_token"`, la descripción «Invalid Authorization header format, expected
  'Bearer TOKEN'» y `resource_metadata` en `WWW-Authenticate` (test `cabecera con algo detrás del token 401`).
- El esquema no distingue mayúsculas: `bearer <token>` vale (test `el esquema Bearer no distingue mayúsculas`).
- Si no hay cabecera, deja pasar la petición y es `requireBearerAuth` quien responde 401 «Missing Authorization
  header».

### `requireBearerAuth` y el verificador

`requireBearerAuth` es el middleware de autenticación del SDK. Recibe un verificador que el gestor construye
con su propio `ValidadorEntra`:

```ts
function verificador(validador: ValidadorEntra, apiClientId: string): OAuthTokenVerifier {
  return {
    async verifyAccessToken(token) {
      const identidad = await verificarTokenGestor(validador, apiClientId, token);
      if (identidad === null) throw new InvalidTokenError("Token no válido");
      return {
        token,
        clientId: identidad.appId ?? "",
        scopes: [...(identidad.scopes.size > 0 ? identidad.scopes : identidad.roles)].sort(),
        expiresAt: identidad.expira,
        extra: { llamante: new Llamante(identidad) },
      };
    },
  };
}
```

- Si `verificarTokenGestor` devuelve `null`, el SDK responde 401 con la descripción «Token no válido». El motivo
  concreto del rechazo se queda en el log del gestor y nunca llega al cliente
  (ver [Qué se rechaza y con qué respuesta](05-identidad-y-token.md#qué-se-rechaza-y-con-qué-respuesta)).
- No se pasan `requiredScopes`: el SDK no filtra por ámbito y cada herramienta decide. El campo `scopes` del
  `AuthInfo` (los ámbitos o, si no hay, los roles) es informativo; los permisos se deciden con el `Llamante`.
- `expiresAt` es el `exp` del token. El SDK lo exige y rechaza el token en cuanto pasa, sin el margen de reloj
  del validador ([La caducidad en `/mcp`](05-identidad-y-token.md#la-caducidad-en-mcp-el-sdk-no-da-margen)).
- `extra.llamante` lleva el [`Llamante`](#el-llamante-quién-llama-según-el-token) ya construido. Es lo único que
  las herramientas usan para saber quién llama.

### La protección del transporte: hosts permitidos y `Origin`

`seguridadDelTransporte` reproduce el `TransportSecurityMiddleware` del SDK de Python, la protección contra el
DNS rebinding:

```ts
/** Un host permitido coincide exacto o, si acaba en `:*`, con cualquier puerto (como el SDK de Python). */
function hostPermitido(host: string | undefined, permitidos: readonly string[]): boolean {
  if (!host) return false;
  return permitidos.some((permitido) =>
    permitido.endsWith(":*") ? host.startsWith(permitido.slice(0, -1)) : host === permitido,
  );
}
```

- **421 «Invalid Host header»** si la cabecera `Host` no está en `GESTOR_HOSTS_PERMITIDOS` (por defecto
  `gestor:8001,localhost:8001,127.0.0.1:8001`). La comparación incluye el puerto: `gestor.interno` no coincide
  con `gestor.interno:8443`. Un valor que acaba en `:*` admite cualquier puerto, pero no la ausencia de puerto.
- **403 «Invalid Origin header»** si llega cualquier cabecera `Origin`. No se admite ningún origen: los
  navegadores la envían, y ningún navegador tiene por qué hablar con el gestor.
- Cada rechazo deja un aviso en el log («Petición MCP rechazada: Host no permitido» u «Origin no permitido»),
  sin la cabecera recibida.

El DNS rebinding es un ataque desde el navegador: una página maliciosa hace que su propio dominio resuelva a la
IP del gestor y le manda peticiones con su `Host`. Comprobar el `Host` y rechazar el `Origin` corta esa vía.

El transporte del SDK de TypeScript trae su propia protección (`enableDnsRebindingProtection`), pero no se usa:
en la versión instalada responde 403 en vez de 421 y compara el host exacto, sin el comodín `:*`. El contrato con
Python pide 421 y el comodín, así que la comprobación es propia.

| Test ([`configuracion.test.ts`](../src/configuracion.test.ts)) | Qué fija |
| --- | --- |
| `el gestor solo atiende los hosts configurados` | 200 con el host configurado y 421 con otro. |
| `el host se compara con su puerto` | 421 sin puerto y con otro puerto. |
| `un host con :* admite cualquier puerto` | 200 con cualquier puerto, 421 sin puerto. |
| `una petición con Origin recibe 403` | 403 con un `Origin` de navegador. |
| `sin token en un host no permitido responde 401, como Python` | El token se comprueba antes que el host. |

### Los metadatos del recurso protegido

Un cliente MCP que recibe un 401 puede descubrir dónde pedir el token leyendo los metadatos del recurso
protegido (RFC 9728). El gestor los publica con el `metadataHandler` del SDK:

```ts
  // RFC 9728: los metadatos del recurso protegido, en la ruta que corresponde a la URL del recurso.
  app.use(
    new URL(urlMetadatos).pathname,
    metadataHandler({
      // El `aud` de Entra es el client id del gestor, no esta URL: la audiencia la comprueba el validador.
      resource: ajustes.gestorUrlRecurso,
      authorization_servers: [validador.emisor],
      bearer_methods_supported: ["header"],
    }),
  );
```

- La ruta sale de `GESTOR_URL_RECURSO` con `getOAuthProtectedResourceMetadataUrl`: con el valor por defecto,
  `http://gestor:8001/mcp`, queda en `/.well-known/oauth-protected-resource/mcp`.
- El servidor de autorización es el emisor v2 de Entra del tenant (`validador.emisor`).
- Cada 401 de `/mcp` lleva esa URL en `resource_metadata`, construida con la configuración y no con la cabecera
  `Host` de la petición (test `la url del recurso sale de la configuracion`).
- La ruta es pública: no pide token, solo admite `GET` y `OPTIONS` y el handler del SDK abre CORS a cualquier
  origen. No contiene nada secreto (test `publica los metadatos del recurso protegido`).

## Sin sesión: un servidor y un transporte nuevos por petición

Cada `POST /mcp` crea su propio servidor MCP y su propio transporte, y los cierra cuando se cierra la respuesta:

```ts
function manejadorMcp(deps: DependenciasMcp): express.RequestHandler {
  return async (peticion, respuesta, siguiente) => {
    const servidor = crearServidorMcp(deps);
    const transporte = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
    respuesta.on("close", () => {
      void transporte.close();
      void servidor.close();
    });
    try {
      await servidor.connect(transporte);
      await transporte.handleRequest(peticion, respuesta);
    } catch (excepcion) {
      siguiente(excepcion);
    }
  };
}
```

Por qué así:

- **No hace falta sesión.** El cliente de Python del agente abre una conexión por llamada, así que no hay nada
  que guardar entre peticiones. `sessionIdGenerator: undefined` pone el transporte en modo sin sesión: no
  devuelve identificador de sesión ni lo valida.
- **El SDK no deja reutilizarlos.** Un transporte sin sesión lanza un error si se usa para una segunda petición,
  y un servidor solo puede estar conectado a un transporte a la vez. Crear los dos por petición permite atender
  peticiones simultáneas sin compartir estado.
- **Cada llamada se sostiene sola.** No hay sesión que robar ni memoria de quién llamó antes: cada petición trae
  su token, se valida y el `Llamante` vive lo que vive esa petición.
- **Respuesta JSON.** `enableJsonResponse: true` hace que el transporte responda con un JSON y no con un flujo de
  eventos.

El precio es crear un servidor y registrar las cuatro herramientas en cada petición. La decisión está en el ADR
[0002](adr/0002-mcp-sin-sesion.md).

```mermaid
sequenceDiagram
    participant C as Cliente MCP
    participant E as Express
    participant A as requireBearerAuth
    participant V as ValidadorEntra
    participant S as McpServer nuevo
    participant H as Herramienta
    participant P as Postgres
    C->>E: POST /mcp con Bearer
    E->>A: cabecera ya comprobada
    A->>V: verificarTokenGestor
    V-->>A: Identidad o null
    A-->>C: 401 si no vale
    A->>E: AuthInfo con el Llamante
    E->>E: Host y Origin
    E->>S: servidor y transporte nuevos
    S->>S: valida los argumentos con zod
    S->>H: argumentos y authInfo
    H->>H: permisos con el Llamante
    H->>P: consulta con parámetros
    P-->>H: filas
    H-->>C: structuredContent o un código de error
    S->>S: se cierran al cerrarse la respuesta
```

## Las cuatro herramientas

| Herramienta | Argumentos | Salida en `structuredContent` | Quién puede llamarla | Errores propios |
| --- | --- | --- | --- | --- |
| `leer_documento` | `documento_id` | `documento_id`, `texto`, `numeros_procedimiento`, `nifs` | El agente, cualquier documento. Una persona, si comparte grupo con el documento. | `permiso_denegado`; `documento_no_encontrado` (solo al agente). |
| `buscar_expedientes` | `documento_id`, `numero_procedimiento` (o `null`), `nifs` (hasta 50), `consulta` | `candidatos`: hasta 5, con `id`, `numero_procedimiento`, `titulo`, `nifs`, `grupo` y `puntuacion` | Solo el agente. | `permiso_denegado`. |
| `describir_expedientes` | `expediente_ids` (hasta 50) | `expedientes`: los pedidos que existan y pueda ver, en el mismo orden, con `puntuacion` 0 | El agente, todos. Una persona, solo los de sus grupos. | `permiso_denegado`. |
| `archivar_documento` | `documento_id`, `expediente_id`, `tipo_documento` | `archivado` y `ya_estaba` | Solo una persona, si el grupo del expediente está entre los suyos y entre los del documento. | `permiso_denegado`; `ya_archivado_en_otro_expediente`. |

Las cuatro pueden devolver además `error_interno` si algo falla de forma inesperada
([Los errores](#los-errores-códigos-fijos-y-sin-datos)).

### Los argumentos, con zod

Los esquemas de entrada son objetos de zod. Estas son las líneas de [`servidor-mcp.ts`](../src/mcp/servidor-mcp.ts),
tal cual; los comentarios con el nombre de cada herramienta se han añadido aquí para separarlas:

```ts
// leer_documento
      inputSchema: { documento_id: z.string() },

// buscar_expedientes
      inputSchema: {
        documento_id: z.string(),
        numero_procedimiento: z.string().nullable(),
        nifs: z.array(z.string()).max(MAX_IDS),
        consulta: z.string(),
      },

// describir_expedientes
      inputSchema: { expediente_ids: z.array(z.string()).max(MAX_IDS) },

// archivar_documento
      inputSchema: {
        documento_id: z.string(),
        expediente_id: z.string(),
        tipo_documento: z.enum(TIPOS_DOCUMENTO),
      },
```

- `MAX_IDS` vale 50: es el tope de NIF en una búsqueda y de ids en una descripción.
- `tipo_documento` es uno de los `TIPOS_DOCUMENTO` de [`modelos.ts`](../src/dominio/modelos.ts): `demanda`,
  `contestacion`, `sentencia`, `auto`, `providencia`, `diligencia`, `escrito`, `contrato` u `otro`.
- Todos los argumentos son obligatorios. `numero_procedimiento` admite `null`, pero hay que enviarlo.
- El SDK valida los argumentos **antes** de llamar a la herramienta. Si no cumplen el esquema, responde con un
  error de herramienta cuyo texto es el mensaje de validación del SDK («MCP error -32602: Input validation error:
  …»), no uno de los códigos del gestor, y la herramienta no se ejecuta (tests `rechaza más de 50 NIF sin llegar
  a buscar`, que comprueba que no se calcula ningún embedding, y `rechaza más de 50 ids`).
- Una id de documento que no tiene forma de UUID no llega a Postgres: el repositorio la trata como un documento
  que no existe.

### La salida: `structuredContent` y el mismo JSON como texto

Las salidas también tienen esquema, con los mismos campos que los modelos de Python:

```ts
const esquemaCandidato = z
  .object({
    id: z.string(),
    numero_procedimiento: z.string(),
    titulo: z.string(),
    nifs: z.array(z.string()),
    grupo: z.string(),
    puntuacion: z.number(),
  })
  .describe("Expediente candidato recuperado para un documento.");

const DocumentoLeido = z.object({
  documento_id: z.string(),
  texto: z.string(),
  numeros_procedimiento: z.array(z.string()),
  nifs: z.array(z.string()),
});

const ResultadoBusqueda = z.object({ candidatos: z.array(esquemaCandidato) });

const ExpedientesDescritos = z.object({ expedientes: z.array(esquemaCandidato) });

const ResultadoArchivo = z.object({
  archivado: z.boolean().describe("El documento queda archivado en ese expediente"),
  ya_estaba: z.boolean().describe("Ya estaba archivado ahí antes de esta llamada"),
});
```

Una respuesta correcta lleva el objeto en `structuredContent` y el mismo objeto serializado como único bloque de
texto, para los clientes que solo leen el texto (test `persona del grupo lee`):

```ts
function resultado(salida: Record<string, unknown>): CallToolResult {
  return { content: [{ type: "text", text: JSON.stringify(salida) }], structuredContent: salida };
}
```

### Las anotaciones

`leer_documento`, `buscar_expedientes` y `describir_expedientes` se declaran con `readOnlyHint: true`.
`archivar_documento` lleva `readOnlyHint: false`, `destructiveHint: false` e `idempotentHint: true`. Son pistas
para el cliente: los permisos no dependen de ellas. El test `anuncia las cuatro herramientas con los argumentos,
salidas y anotaciones de Python` fija nombres, anotaciones, campos obligatorios, `maxItems: 50` y la lista de
tipos.

### Qué hace cada una

- **`leer_documento`** devuelve el texto del documento y los números de procedimiento y NIF que el gestor sacó
  de él al recibirlo en la bandeja: su propia copia, no lo que diga quien llama. Al agente, un documento que no
  existe le da `documento_no_encontrado`; a una persona, `permiso_denegado`, igual que uno ajeno.
- **`buscar_expedientes`** embebe la `consulta` y busca, solo entre los expedientes cuyo grupo está en los
  `grupos_permitidos` del documento, primero las coincidencias exactas por número o NIF (puntuación 1.0) y después
  los más parecidos. Devuelve como mucho `MAX_CANDIDATOS` (5). No tiene ningún argumento de grupos: quien llama
  solo indica el documento. La consulta SQL está en [7. Datos y persistencia](07-datos-y-persistencia.md).
- **`describir_expedientes`** devuelve los expedientes pedidos que existan, en el orden pedido. Al agente se le
  pasan todos (`grupos = null`); a una persona, solo los de sus grupos. Los que no existen o no puede ver se
  omiten sin error.
- **`archivar_documento`** archiva el documento a nombre del `oid` de la persona. Es idempotente: una segunda
  llamada igual devuelve `ya_estaba: true` sin tocar nada; si el documento ya está en otro expediente, responde
  `ya_archivado_en_otro_expediente` y no lo mueve. La fila se bloquea mientras tanto (ver
  [El archivado sin duplicados](07-datos-y-persistencia.md#el-archivado-sin-duplicados)).

## El `Llamante`: quién llama, según el token

Las herramientas no miran el token ni los argumentos para saber quién llama: miran el `Llamante`. Se construye
una sola vez por petición, en el verificador de `app.ts`, a partir de la `Identidad` que devolvió la validación
del token. Está en [`llamante.ts`](../src/mcp/llamante.ts):

```ts
export const ROL_LEER = "Documentos.Leer";
export const AMBITO_GESTIONAR = "Documentos.Gestionar";

/**
 * Se construye solo desde la `Identidad` que devuelve la validación del token: nunca con datos de
 * la petición. Es inmutable y copia los conjuntos, así que nadie lo cambia después.
 */
export class Llamante {
  readonly oid: string;
  readonly esAplicacion: boolean;
  readonly scopes: ReadonlySet<string>;
  readonly roles: ReadonlySet<string>;
  readonly grupos: ReadonlySet<string>;

  constructor(identidad: Identidad) {
    this.oid = identidad.oid;
    this.esAplicacion = identidad.esAplicacion;
    this.scopes = new Set(identidad.scopes);
    this.roles = new Set(identidad.roles);
    this.grupos = new Set(identidad.grupos);
    Object.freeze(this);
  }

  /** Token de aplicación con el rol de lectura. */
  get esAgente(): boolean {
    return this.esAplicacion && this.roles.has(ROL_LEER);
  }

  /** Token delegado con el ámbito de gestión. */
  get esPersona(): boolean {
    return !this.esAplicacion && this.scopes.has(AMBITO_GESTIONAR);
  }

  /** Comparte algún grupo con la lista indicada. */
  comparteGrupoCon(grupos: readonly string[]): boolean {
    return grupos.some((grupo) => this.grupos.has(grupo));
  }
}
```

- **Cómo llega a la herramienta.** `requireBearerAuth` deja el `AuthInfo` en la petición, el transporte se lo pasa
  a la herramienta como `extra.authInfo` y `llamanteDe` lo saca. Solo acepta una instancia de `Llamante`
  (`instanceof`): nada que llegue como JSON puede hacerse pasar por uno.
- **Rol frente a ámbito.** Un token es de aplicación si no trae `scp` y sí `roles` (lo decide el validador; ver
  [La identidad que sale](05-identidad-y-token.md#la-identidad-que-sale)). El agente es un token de aplicación con
  el rol `Documentos.Leer`; una persona, un token delegado con el ámbito `Documentos.Gestionar`. Un token de
  aplicación nunca es persona, aunque traiga grupos y un rol que se llame `Documentos.Gestionar` (test `app no
  puede archivar`). Un token válido que no es ni lo uno ni lo otro recibe `permiso_denegado` en todo.
- **Grupos y equipos.** Los grupos son los ids de grupos de seguridad de Entra que trae la claim `groups`; cada
  uno representa un equipo (en los tests, `GRUPO_MERCANTIL` y `GRUPO_LABORAL`). El gestor no traduce nombres ni
  consulta Graph: compara ids. Si el token no trae `groups`, el llamante no tiene grupos y una persona no ve nada.

```mermaid
flowchart LR
    T["Token validado"] --> I["Identidad<br/>oid, scopes, roles, grupos,<br/>esAplicacion"]
    I --> L["Llamante<br/>inmutable"]
    L --> Q{"¿Qué es?"}
    Q -->|"aplicación con<br/>Documentos.Leer"| AG["Agente<br/>sus grupos no se usan"]
    Q -->|"delegado con<br/>Documentos.Gestionar"| PE["Persona<br/>sus grupos de groups"]
    Q -->|"cualquier otro"| NI["Ninguno<br/>permiso_denegado"]
```

Dónde entran los grupos en cada decisión:

| Herramienta | Grupos que se comparan |
| --- | --- |
| `leer_documento` (persona) | Los de la persona con los `grupos_permitidos` del documento: basta uno en común (`comparteGrupoCon`). |
| `buscar_expedientes` (agente) | El `grupo` de cada expediente con los `grupos_permitidos` del documento, en el `WHERE` de la consulta. |
| `describir_expedientes` (persona) | El `grupo` de cada expediente con los de la persona, en el `WHERE`. |
| `archivar_documento` (persona) | El `grupo` del expediente tiene que estar entre los de la persona **y** entre los del documento. |

Los `grupos_permitidos` de un documento son los grupos del token de quien lo subió, guardados al recibirlo en la
bandeja ([6. La bandeja](06-bandeja-y-extraccion.md)). Nadie los pasa como argumento.

## Cómo decide el gestor ante cada llamada

```mermaid
flowchart TD
    A["tools/call ya autenticada<br/>Host y Origin correctos"] --> Z{"¿Argumentos válidos<br/>según zod?"}
    Z -->|"no"| EZ["Error de validación del SDK<br/>la herramienta no se ejecuta"]
    Z -->|"sí"| K{"¿Quién llama?"}
    K -->|"agente"| AG{"¿Qué herramienta?"}
    K -->|"persona"| PE{"¿Qué herramienta?"}
    K -->|"ninguno"| D["permiso_denegado"]
    AG -->|"archivar"| D
    AG -->|"leer"| AL{"¿Existe el documento?"}
    AL -->|"no"| NF["documento_no_encontrado"]
    AL -->|"sí"| OK1["Texto, números y NIF"]
    AG -->|"buscar"| OK2["Hasta 5 candidatos<br/>de los grupos del documento"]
    AG -->|"describir"| OK3["Todos los pedidos<br/>que existan"]
    PE -->|"buscar"| D
    PE -->|"describir"| OK4["Solo los de sus grupos"]
    PE -->|"leer"| PL{"¿Existe y comparte grupo<br/>con el documento?"}
    PL -->|"no"| D
    PL -->|"sí"| OK1
    PE -->|"archivar"| PA{"¿Existe el documento, el expediente<br/>es de sus grupos y su grupo está<br/>en los del documento?"}
    PA -->|"no"| D
    PA -->|"sí"| AR{"¿Ya archivado?"}
    AR -->|"en otro expediente"| YA["ya_archivado_en_otro_expediente"]
    AR -->|"en ese mismo"| OK5["archivado, ya_estaba true"]
    AR -->|"no"| OK6["Archiva a nombre de su oid<br/>ya_estaba false"]
```

Cualquier excepción dentro de una herramienta, en cualquier rama, acaba en `error_interno`.

## Los errores: códigos fijos y sin datos

Un error de herramienta lleva `isError: true`, un único bloque de texto con un código fijo y nada más: ni
`structuredContent`, ni un segundo bloque, ni el mensaje de ninguna excepción.

| Código | Cuándo | Quién lo recibe |
| --- | --- | --- |
| `permiso_denegado` | El llamante no puede usar esa herramienta; una persona pide un documento ajeno o que no existe; el archivado no cumple la regla de grupos o el documento no existe. | Cualquiera. |
| `documento_no_encontrado` | `leer_documento` de un documento que no existe. | Solo el agente. |
| `ya_archivado_en_otro_expediente` | `archivar_documento` de un documento que ya está en otro expediente. No se mueve. | Solo una persona. |
| `error_interno` | Una excepción inesperada dentro de la herramienta: Postgres caído, el proveedor de embeddings que no responde… | Cualquiera. |

```ts
/** Error de herramienta con un código fijo y ningún dato más. */
function error(codigo: string): CallToolResult {
  return { content: [{ type: "text", text: codigo }], isError: true };
}
```

Todas las herramientas pasan por el mismo envoltorio, que les da el llamante y convierte cualquier excepción en
`error_interno`:

```ts
function herramienta<A>(
  nombre: string,
  cuerpo: (argumentos: A, llamante: Llamante | null) => Promise<CallToolResult>,
): (argumentos: A, extra: { authInfo?: AuthInfo }) => Promise<CallToolResult> {
  return async (argumentos, extra) => {
    try {
      return await cuerpo(argumentos, llamanteDe(extra.authInfo));
    } catch (excepcion) {
      const tipo = excepcion instanceof Error ? excepcion.name : typeof excepcion;
      registro.aviso(`Error inesperado en ${nombre} (${tipo})`);
      return error(ERROR_INTERNO);
    }
  };
}
```

Por qué los errores no llevan datos:

- **Para no responder a la pregunta «¿existe?».** A una persona, un documento ajeno y uno inexistente le dan
  exactamente la misma respuesta (test `persona no sabe si un documento existe`, que compara las dos con
  `toEqual`). El agente sí recibe `documento_no_encontrado`, porque puede leer cualquier documento y saber si
  existe no le da nada nuevo.
- **Porque el mensaje de una excepción puede llevar datos.** Un fallo de Postgres o del proveedor de embeddings
  puede repetir argumentos, texto de un documento, un NIF o la dirección de la base. Por eso ni el cliente ni el
  log reciben el mensaje: en el log solo queda el tipo del error (tests `una excepción del repositorio no llega
  al cliente` y `un fallo del embebedor no llega al cliente ni al log`, con un mensaje que lleva una IP y un NIF).
- **Porque los clientes deciden por el código.** El cliente de Python de `expedientes-ia` distingue
  `permiso_denegado` del resto; no necesita más.

Un permiso denegado deja en el log una línea con la herramienta y el tipo de llamante («sin identidad»,
«aplicación» o «persona»), sin el `oid`, sin los argumentos y sin el token:

```ts
function denegado(herramienta: string, llamante: Llamante | null): CallToolResult {
  const tipo = llamante === null ? "sin identidad" : llamante.esAplicacion ? "aplicación" : "persona";
  registro.info(`Permiso denegado en ${herramienta} (${tipo})`);
  return error(PERMISO_DENEGADO);
}
```

## La matriz de permisos, tal como la prueban los tests

| Herramienta | Agente (aplicación con `Documentos.Leer`) | Persona del grupo | Persona de otro grupo | Token válido sin el rol ni el ámbito |
| --- | --- | --- | --- | --- |
| `leer_documento` | Sí, cualquier documento. | Sí. | `permiso_denegado`. | `permiso_denegado`. |
| `buscar_expedientes` | Sí, dentro de los grupos del documento. | `permiso_denegado`. | `permiso_denegado`. | `permiso_denegado`. |
| `describir_expedientes` | Sí, todos. | Solo los de sus grupos. | Solo los de sus grupos. | `permiso_denegado`. |
| `archivar_documento` | `permiso_denegado`. | Sí, en un expediente de su grupo y del documento. | `permiso_denegado`. | `permiso_denegado`. |

[`src/mcp/permisos.test.ts`](../src/mcp/permisos.test.ts) prueba esta matriz de punta a punta: cada test arranca
una app nueva en un puerto libre, le habla con el cliente MCP oficial del SDK por HTTP, con tokens firmados por
una clave de prueba ([Cómo se prueba sin Entra](05-identidad-y-token.md#cómo-se-prueba-sin-entra-claves-falsas)),
y comprueba el resultado y, cuando hace falta, la fila en una base de Postgres real. Porta
`test_permisos_mcp.py` del gestor de Python (de `expedientes-ia`) y cada `it` lleva el nombre del test que porta.
Tiene 33 tests en siete bloques. Un rechazo se da por bueno solo si el texto es exactamente `permiso_denegado`, sin
`structuredContent` y con un único bloque (la función `denegado` del test).

Los datos de cada test: tres expedientes (`EXP-001` y `EXP-002` del grupo mercantil, `EXP-005` del laboral) y una
demanda subida por Ana con el grupo mercantil. Ana es del grupo mercantil y Luis, del laboral.

| Bloque | Test | Qué demuestra |
| --- | --- | --- |
| `archivar` | `app no puede archivar` | Ni el token del agente ni uno de aplicación con grupos y el rol `Documentos.Gestionar` archivan; el documento sigue en la bandeja. |
| | `persona sin grupo no archiva` | Luis no archiva en un expediente mercantil. |
| | `persona no archiva en expediente ajeno al documento` | Luis no archiva en su propio expediente laboral un documento que solo es del grupo mercantil. |
| | `persona con grupo archiva e idempotente` | Ana archiva; la segunda llamada da `ya_estaba: true`; quedan `archivado_por` y `archivado_en`. |
| | `archivar en otro expediente no mueve el documento` | `ya_archivado_en_otro_expediente`, sin datos, y el documento sigue donde estaba. |
| | `persona sin ambito no archiva` | Un token delegado de Ana con otro ámbito no es persona. |
| | `archivar documento inexistente es permiso denegado` | Un documento que no existe da `permiso_denegado`. |
| `leer` | `persona ajena no lee` | Luis no lee el documento mercantil. |
| | `persona del grupo lee` | Ana lee; el texto del resultado es el mismo JSON que `structuredContent`. |
| | `app lee con el rol` | El agente lee. |
| | `app sin rol no lee` | Un token de aplicación sin `Documentos.Leer` no lee. |
| | `app recibe no encontrado si el documento no existe` | Al agente, `documento_no_encontrado`. |
| | `persona no sabe si un documento existe` | Inexistente, id que no es UUID y ajeno dan la misma respuesta. |
| `buscar` | `buscar filtra por grupos del documento` | Con el número, los NIF y una consulta del expediente laboral, solo salen los mercantiles. |
| | `buscar pone primero la coincidencia exacta` | La coincidencia por número va primero, con puntuación 1.0. |
| | `persona no puede buscar` | Una persona no busca. |
| | `app sin rol no busca` | Sin el rol no se busca ni se calcula el embedding. |
| | `buscar embebe la consulta con prefijo de consulta` | Sin embebedor inyectado, la consulta va a Ollama con `search_query: `. |
| | `rechaza más de 50 NIF sin llegar a buscar` | El esquema corta antes de ejecutar la herramienta. |
| `describir` | `describir app ve todos` | El agente ve los de los dos grupos; uno inexistente se omite. |
| | `describir persona solo ve los de sus grupos` | Luis solo ve el laboral. |
| | `app sin rol no describe` | Sin el rol, `permiso_denegado`. |
| | `rechaza más de 50 ids` | El esquema corta con 51 ids. |
| `tokens` | `sin token 401` | Sin cabecera, 401. |
| | `token de otra app 401` | Un token de aplicación con otro `azp`, 401. |
| | `token para otra audiencia 401` | Otra `aud`, 401. |
| | `token sin ámbitos ni roles 401` | Ni `scp` ni `roles`, 401. |
| | `cabecera con algo detrás del token 401` | `Bearer <token> basura`, 401 con `resource_metadata`. |
| | `el esquema Bearer no distingue mayúsculas` | `bearer`, 200. |
| | `el token no aparece en logs ni respuestas` | Los rechazos quedan en el log, pero ni el log ni las respuestas contienen el token. |
| `errores inesperados` | `una excepción del repositorio no llega al cliente` | Con un pool roto: `error_interno` sin el mensaje en leer, archivar y describir. |
| | `un fallo del embebedor no llega al cliente ni al log` | El aviso nombra la herramienta, pero no el mensaje. |
| `contrato` | `anuncia las cuatro herramientas con los argumentos, salidas y anotaciones de Python` | Nombre, instrucciones, herramientas, anotaciones y esquemas. |

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`src/app.ts`](../src/app.ts) | `verificador`, `cabeceraBearerEstricta`, `hostPermitido`, `seguridadDelTransporte`, `manejadorMcp`, `metodoNoPermitido`, los metadatos del recurso protegido y el orden de las barreras en `crearApp`. |
| [`src/mcp/servidor-mcp.ts`](../src/mcp/servidor-mcp.ts) | `crearServidorMcp`, las cuatro herramientas, sus esquemas de entrada y salida, `herramienta`, `denegado`, `error` y los códigos. |
| [`src/mcp/llamante.ts`](../src/mcp/llamante.ts) | `Llamante`, `ROL_LEER`, `AMBITO_GESTIONAR` y `llamanteDe`. |
| [`src/dominio/repositorio.ts`](../src/dominio/repositorio.ts) | `obtenerDocumento`, `buscarExpedientes`, `describirExpedientes` y `archivar`, con el filtro por grupos en SQL. |
| [`src/dominio/modelos.ts`](../src/dominio/modelos.ts) | `TIPOS_DOCUMENTO`, `Candidato` y `MAX_CANDIDATOS`. |
| [`src/mcp/permisos.test.ts`](../src/mcp/permisos.test.ts) | La matriz de permisos por HTTP con el cliente MCP oficial: 33 tests. |
| [`src/configuracion.test.ts`](../src/configuracion.test.ts) | Hosts permitidos, `Origin`, URL del recurso y metadatos. |
| [`pruebas/apoyo-gestor.ts`](../pruebas/apoyo-gestor.ts) | Datos de los tests, `tokenAgente`, `tokenPersona`, `servir` y `llamarHerramienta`. |

<!-- navegacion -->

---

[← 3. Funcionamiento paso a paso](03-funcionamiento-paso-a-paso.md) · [Índice](README.md) · [5. Identidad: el token de Entra ID →](05-identidad-y-token.md)
