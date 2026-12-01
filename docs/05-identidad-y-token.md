# 5. Identidad: el token de Entra ID

Este apartado explica cómo sabe el gestor quién le llama: qué tokens de Entra ID recibe y de dónde vienen, cómo
los valida `ValidadorEntra` (con `jose` para la firma y reglas propias para las claims, iguales que las de PyJWT
en el gestor de Python), qué exige además `verificarTokenGestor`, qué se rechaza y con qué respuesta, y cómo se
prueba todo sin Entra. Es para quien vaya a tocar la validación, a depurar un 401 o a entender por qué un token
vale en un gestor y no en otro. Qué hace cada herramienta con la identidad está en
[4. El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md).

## Dos identidades, un solo validador

Al gestor llegan dos clases de token, los dos emitidos por Entra ID para él (`aud` igual a `GESTOR_CLIENT_ID`):

- **El del agente**: un token de aplicación que la API pide para sí misma (client credentials). No trae `scp`,
  trae el rol `Documentos.Leer` y su `azp` es el client id de la API.
- **El de una persona**: un token delegado que la API obtiene con On-Behalf-Of a partir del token de quien está
  usando la web. Trae el ámbito `Documentos.Gestionar`, el `oid` de la persona y sus grupos en `groups`.

Los dos se validan con la misma instancia de `ValidadorEntra`, que `crearApp` crea con el tenant y el client id
del gestor:

```ts
  const validador = deps.validador ?? new ValidadorEntra(ajustes.entraTenantId, ajustes.gestorClientId);
```

Esa instancia la usan `/mcp` y `POST /bandeja`. El gestor no pide tokens para validar ni guarda ningún secreto de
Entra: solo necesita las claves públicas del tenant. (El único token que pide es para Azure OpenAI, cuando los
embeddings van allí, con una credencial de `@azure/identity` y sin clave; ver
[Embeddings: para qué se usan](06-bandeja-y-extraccion.md#embeddings-para-qué-se-usan).)

## El recorrido del token

Los flujos que producen esos tokens (la web, la API, el worker del agente y Entra ID) viven en `expedientes-ia`;
el gestor solo ve el token final de cada llamada. Su forma está reproducida en los tests con `tokenAgente` y
`tokenPersona` de [`pruebas/apoyo-gestor.ts`](../pruebas/apoyo-gestor.ts). El detalle de cada flujo está en el
apartado de identidad de `expedientes-ia`,
[`docs/06-identidad-entra-y-obo.md`](https://github.com/pedroleni/expedientes-ia/blob/main/docs/06-identidad-entra-y-obo.md).

```mermaid
sequenceDiagram
    participant P as Persona
    participant W as Web SPA
    participant E as Entra ID
    participant A as API
    participant K as Worker del agente
    participant G as Gestor
    P->>W: inicia sesión
    W->>E: pide un token para la API
    E-->>W: token con la aud de la API
    W->>A: petición con Bearer
    A->>E: On-Behalf-Of con el token de la persona
    E-->>A: token OBO, aud GESTOR_CLIENT_ID,<br/>scp Documentos.Gestionar, groups
    A->>G: POST /bandeja o herramienta MCP con el OBO
    Note over G: valida y la trata como persona
    K->>E: client credentials con la identidad de la API
    E-->>K: token de aplicación, aud GESTOR_CLIENT_ID,<br/>roles Documentos.Leer, azp de la API
    K->>G: leer, buscar y describir por MCP
    Note over G: valida y lo trata como agente
```

Tres consecuencias:

1. **La web nunca llega al gestor.** Su token tiene la audiencia de la API y el gestor lo rechazaría
   (`audiencia`).
2. **Archivar exige a una persona.** El token del agente no trae el ámbito delegado y nunca cuenta como persona:
   lo que impide que el agente archive es la forma de su token, no una comprobación dentro del agente.
3. **Los grupos viajan en el token.** Los `grupos_permitidos` de un documento y los permisos de cada persona salen
   de la claim `groups` del token validado; el gestor no consulta Graph.

| | Token de aplicación (agente) | Token OBO (persona) |
| --- | --- | --- |
| Cómo se obtiene, en `expedientes-ia` | Client credentials de la API. | On-Behalf-Of de la API con el token de la persona. |
| `scp` | No lo trae. | `Documentos.Gestionar`. |
| `roles` | `Documentos.Leer`. | Puede traer roles; para el gestor no cuentan. |
| `groups` | No se usan. | Los de la persona. |
| `azp` | Tiene que ser `API_CLIENT_ID`. | No se comprueba. |
| En `/mcp` | Agente: leer, buscar y describir. | Persona: leer, describir y archivar. |
| En `POST /bandeja` | 403: no trae `scp`. | 201. |

## Cómo se valida: `jose` para la firma, reglas propias para las claims

`ValidadorEntra` ([`validador.ts`](../src/identidad/validador.ts)) valida tokens de acceso v2 de Entra ID. La
firma y el JWKS los resuelve `jose`; las reglas de las claims están escritas en el propio validador, porque
`jose` es más permisiva por defecto que PyJWT: acepta `aud` como lista y no mira si `iat` está en el futuro. El
objetivo es que el gestor de TypeScript y el de Python acepten y rechacen los mismos tokens. La decisión está en
el ADR [0003](adr/0003-token-con-jose-y-reglas-propias.md).

Las constantes que fijan esas reglas:

```ts
const AUTORIDAD_ENTRA = "https://login.microsoftonline.com";
const ALGORITMOS = ["RS256"];
// Entra siempre las emite; si falta alguna, el token no es de Entra.
const CLAIMS_OBLIGATORIAS = ["exp", "iat", "nbf", "iss", "aud", "tid", "oid"];
// Tolerancia ante relojes algo desincronizados al comprobar exp, nbf e iat.
const MARGEN_RELOJ_SEGUNDOS = 60;
// El JWKS de Entra se guarda cinco minutos, como el `PyJWKClient(lifespan=300, timeout=10)` de Python.
const CACHE_JWKS_MS = 300_000;
const PLAZO_JWKS_MS = 10_000;
```

El orden importa: primero lo barato y después lo que puede ir a la red.

```mermaid
flowchart TD
    T["Token"] --> CF{"¿Tenant y audiencia<br/>configurados?"}
    CF -->|"no"| R1["configuracion"]
    CF -->|"sí"| CB{"Cabecera: tres partes, alg RS256<br/>y kid de tipo cadena"}
    CB -->|"no"| R2["formato, algoritmo,<br/>clave o no_valido"]
    CB -->|"sí"| JV{"jwtVerify con el JWKS<br/>firma, RS256, claims obligatorias,<br/>exp y nbf con 60 s de margen"}
    JV -->|"no"| R3["firma, clave, jwks,<br/>caducado, falta_claim…"]
    JV -->|"sí"| FE{"Reglas de PyJWT<br/>nulas, iat, nbf y exp<br/>números finitos y con margen"}
    FE -->|"no"| R4["falta_claim, aun_no_valido,<br/>caducado o formato"]
    FE -->|"sí"| EA{"iss exacto, aud una cadena<br/>igual a GESTOR_CLIENT_ID,<br/>sub y jti cadenas"}
    EA -->|"no"| R5["emisor, audiencia,<br/>falta_claim o no_valido"]
    EA -->|"sí"| TI{"¿tid igual al tenant?"}
    TI -->|"no"| R6["tenant"]
    TI -->|"sí"| ID{"Tipos de oid, scp, roles,<br/>groups, name y azp"}
    ID -->|"no"| R7["claims"]
    ID -->|"sí"| OK["Identidad inmutable"]
    R1 --> ET["ErrorToken<br/>Token no válido"]
    R2 --> ET
    R3 --> ET
    R4 --> ET
    R5 --> ET
    R6 --> ET
    R7 --> ET
```

### Antes de buscar la clave

```ts
/** Como `jwt.get_unverified_header` y las comprobaciones previas de `tokens_entra.py`. */
function comprobarCabecera(token: string): void {
  if (token.split(".").length !== 3) throw rechazo("formato");
  let cabecera: ProtectedHeaderParameters;
  try {
    cabecera = decodeProtectedHeader(token);
  } catch {
    throw rechazo("formato");
  }
  if (Object.hasOwn(cabecera, "kid") && typeof cabecera.kid !== "string") throw rechazo("no_valido");
  if (typeof cabecera.alg !== "string" || !ALGORITMOS.includes(cabecera.alg)) throw rechazo("algoritmo");
  if (!cabecera.kid) throw rechazo("clave");
}
```

- Sin tenant o sin audiencia configurados, ningún token vale (`configuracion`) y se deja un aviso en el log.
- Solo se admite `RS256`. Un token `HS256`, firmado con un secreto compartido en lugar de con una clave de Entra,
  o uno con `alg: none`, sin firma, se rechaza aquí, sin consultar las claves: los tests lo comprueban contando
  las consultas al JWKS falso (`hs256DaErrorSinConsultarClaves`, `algNoneDaErrorSinConsultarClaves`,
  `sinKidDaErrorSinConsultarClaves`).

### La firma y el JWKS

```ts
    // jose también comprueba `exp` y `nbf` con el mismo margen; el resto de reglas, abajo.
    const { payload } = await jwtVerify(token, this.jwks, {
      algorithms: ALGORITMOS,
      requiredClaims: CLAIMS_OBLIGATORIAS,
      clockTolerance: this.margen,
    });
```

- **Las claves.** Por defecto, `jwksDeEntra` usa `createRemoteJWKSet` de `jose` contra
  `https://login.microsoftonline.com/<tenant>/discovery/v2.0/keys`, con `cacheMaxAge: CACHE_JWKS_MS` (cinco
  minutos) y `timeoutDuration: PLAZO_JWKS_MS` (diez segundos), como el `PyJWKClient` de Python. No hay una caché
  por `kid` que no caduque: una clave retirada deja de valer en cuanto expira la caché del conjunto. El test
  `sinJwksUsaElEndpointDeClavesDelTenantConCacheDeCincoMinutos` comprueba la URL y los dos valores sin red.
- **Los fallos del JWKS.** Si no hay clave para el `kid`, el motivo es `clave`. Si Entra no responde a tiempo o la
  lectura falla por cualquier otra razón, es `jwks`: un problema del servidor, no del token, que se registra como
  aviso con el tipo del error.
- **La firma.** Una firma que no corresponde a la clave del `kid` da `firma` (test
  `firmaDeOtraClaveConElMismoKidDaError`). `jose` tampoco acepta claves RSA de menos de 2048 bits (test
  `claveRsaDeMenosDe2048BitsDaError`).
- A `jwtVerify` no se le pasan ni `issuer` ni `audience`: esas dos reglas las aplica el validador, con las de
  PyJWT.

### Las claims, con las reglas de PyJWT

```ts
  /** Obligatorias, `iat`, `nbf` y `exp`, en el orden y con las reglas de PyJWT. Devuelve `exp`. */
  private comprobarObligatoriasYFechas(claims: JWTPayload): number {
    // PyJWT da por ausente una claim con valor `null`.
    if (CLAIMS_OBLIGATORIAS.some((claim) => claims[claim] === undefined || claims[claim] === null)) {
      throw rechazo("falta_claim");
    }
    const ahora = Date.now() / 1000;
    if (fechaEntera(claims.iat, "no_valido") > ahora + this.margen) throw rechazo("aun_no_valido");
    if (fechaEntera(claims.nbf, "formato") > ahora + this.margen) throw rechazo("aun_no_valido");
    const expira = fechaEntera(claims.exp, "formato");
    if (expira <= ahora - this.margen) throw rechazo("caducado");
    return expira;
  }

  /** Emisor exacto, `aud` una cadena igual a la audiencia (`strict_aud`) y `sub`/`jti` cadenas si vienen. */
  private comprobarEmisorYAudiencia(claims: JWTPayload): void {
    if (claims.iss !== this.emisor) throw rechazo("emisor");
    if (esFalsoEnPython(claims.aud)) throw rechazo("falta_claim");
    if (claims.aud !== this.audiencia) throw rechazo("audiencia");
    for (const claim of ["sub", "jti"]) {
      if (Object.hasOwn(claims, claim) && typeof claims[claim] !== "string") throw rechazo("no_valido");
    }
  }
```

| Regla | Qué se exige | Por qué |
| --- | --- | --- |
| Claims obligatorias | `exp`, `iat`, `nbf`, `iss`, `aud`, `tid` y `oid`. Una claim con valor `null` cuenta como ausente. | Entra siempre las emite: si falta alguna, el token no es de Entra. PyJWT trata `null` como ausente. |
| Fechas | Números finitos, truncados como el `int(...)` de PyJWT. `iat` y `nbf` no más de 60 s en el futuro; `exp` no más de 60 s en el pasado. | Sin la comprobación de número finito, un `exp` de `1e400` sería `Infinity` en JavaScript y el token no caducaría nunca (test `fechaNoFinitaDaError`). `jose` no mira `iat`. |
| Emisor | Exactamente `https://login.microsoftonline.com/<tenant>/v2.0`. | Ni otro tenant ni el emisor v1 (`sts.windows.net`). |
| Audiencia | Una cadena igual a `GESTOR_CLIENT_ID`. Una lista se rechaza aunque solo contenga la nuestra; una vacía (`""`, `[]`, `0`, `false`) cuenta como ausente. | Es el `strict_aud` de PyJWT. Un token para la API, o para otra aplicación, no vale aquí. |
| `sub` y `jti` | Si vienen, cadenas. | Como PyJWT. |
| Tenant | `tid` igual a `ENTRA_TENANT_ID`, aparte del emisor. | Un token con el emisor correcto y otro `tid` también se rechaza (test `tidDistintoConEmisorCorrectoDaError`). |
| Tipos | `oid` cadena no vacía; `scp`, `name` y `azp`, cadenas; `roles` y `groups`, listas de cadenas. | Un tipo inesperado no se convierte: se rechaza (`claims`). |

### La identidad que sale

Si todo pasa, el validador devuelve una `Identidad` congelada (`Object.freeze`) con `oid`, `nombre`, `tenant`,
`scopes`, `roles`, `grupos`, `esAplicacion`, `appId` (el `azp`), `audiencia` y `expira` (el `exp`). No guarda el
token. Dos detalles:

- **`scp` se parte como en Python.** Se separa por los mismos blancos que `str.split()` de Python
  (`BLANCOS_DE_PYTHON`), que no son los de `\s` de JavaScript: así un mismo `scp` da los mismos ámbitos en los dos
  gestores (test `losAmbitosSeSeparanConLosMismosEspaciosQueEnPython`).
- **Qué es un token de aplicación.** El que no trae `scp` y sí trae roles:

```ts
    esAplicacion: scp === undefined && roles.size > 0,
```

Un token delegado con roles no es de aplicación (`tokenDelegadoConRolesNoEsDeAplicacion`), y uno sin `scp` ni
roles tampoco (`sinScpNiRolesNoEsDeAplicacion`).

## Lo que el gestor exige además: `verificarTokenGestor`

En `/mcp`, un token válido para el gestor no basta. `verificarTokenGestor` añade las reglas del
`VerificadorEntra` de Python:

```ts
export async function verificarTokenGestor(
  validador: ValidadorEntra,
  apiClientId: string,
  token: string,
): Promise<Identidad | null> {
  let identidad: Identidad;
  try {
    identidad = await validador.validar(token);
  } catch (error) {
    // `ValidadorEntra` ya deja el motivo en el log, nunca el token.
    if (error instanceof ErrorToken) return null;
    throw error;
  }
  if (identidad.scopes.size === 0 && identidad.roles.size === 0) {
    registro.info("Token rechazado en el gestor: no trae ámbitos ni roles");
    return null;
  }
  if (identidad.esAplicacion && (!apiClientId || identidad.appId !== apiClientId)) {
    registro.info("Token de aplicación rechazado en el gestor: no lo ha pedido la API");
    return null;
  }
  return identidad;
}
```

- **Sin ámbitos ni roles, fuera.** Un token así no sirve para nada en el gestor.
- **Un token de aplicación solo vale si lo pidió la API** (`azp` igual a `API_CLIENT_ID`). Así ni un token de otra
  aplicación ni un ID token con roles pasan por el agente. Si `API_CLIENT_ID` está vacío, no pasa ningún token de
  aplicación (test `sinApiClientIdConfiguradoNingunTokenDeAplicacionPasa`); si el token no trae `azp`, tampoco
  (`tokenDeAplicacionSinAzpDaNull`).
- **A un token delegado no se le mira el `azp`.** Vale por su audiencia y su ámbito.
- **Rol frente a ámbito.** Lo que queda lo clasifica el `Llamante`: agente si es de aplicación y trae el rol
  `Documentos.Leer`; persona si es delegado y trae el ámbito `Documentos.Gestionar`
  ([El `Llamante`](04-servidor-mcp-y-herramientas.md#el-llamante-quién-llama-según-el-token)).

`POST /bandeja` no usa `verificarTokenGestor`: llama a `validador.validar` y exige el ámbito
`Documentos.Gestionar`. Un token de aplicación no trae `scp`, así que ahí siempre recibe 403.

## Qué se rechaza y con qué respuesta

| Caso | `/mcp` | `POST /bandeja` |
| --- | --- | --- |
| Sin cabecera `Authorization`. | 401 «Missing Authorization header». | 401 «Falta el token de acceso», `WWW-Authenticate: Bearer`. |
| Cabecera que no es `Bearer <token>`. | 401 «Invalid Authorization header format, expected 'Bearer TOKEN'» (`cabeceraBearerEstricta`). | 401 «Falta el token de acceso» si el esquema no es `Bearer` o no hay nada detrás; si lo es, todo lo que va detrás se valida como token. |
| El validador rechaza el token, por cualquier [motivo](#los-motivos-internos). | 401 «Token no válido». | 401 «Token de acceso no válido», `WWW-Authenticate: Bearer error="invalid_token"`. |
| Válido, pero sin `scp` ni `roles`. | 401 «Token no válido». | 403: le falta el ámbito. |
| De aplicación con un `azp` que no es `API_CLIENT_ID`. | 401 «Token no válido». | 403: no trae `scp`. |
| `exp` pasado hace menos de 60 s. | 401 «Token has expired» ([sin margen](#la-caducidad-en-mcp-el-sdk-no-da-margen)). | Se acepta. |
| Delegado y válido, pero con otro ámbito (por ejemplo, `Expedientes.Usar`). | Pasa la autenticación, pero no es persona: cada herramienta responde `permiso_denegado`. | 403 «Falta el ámbito Documentos.Gestionar», `WWW-Authenticate: Bearer error="insufficient_scope", scope="Documentos.Gestionar"`. |

Todos los 401 de `/mcp` tienen la misma forma: los escribe el SDK, y `cabeceraBearerEstricta` la imita. Por
ejemplo, para un token que el validador rechaza:

```text
WWW-Authenticate: Bearer error="invalid_token", error_description="Token no válido", resource_metadata="http://gestor:8001/.well-known/oauth-protected-resource/mcp"

{"error":"invalid_token","error_description":"Token no válido"}
```

El motivo concreto nunca llega al cliente: un token caducado, uno de otro tenant y uno con la firma mal reciben
exactamente la misma respuesta. El motivo se queda en el log del gestor.

### Los motivos internos

`ErrorToken` lleva siempre el mensaje «Token no válido» y un `motivo` de una lista cerrada, que sirve para el log
y los tests y nunca para el cliente:

| Motivo | Cuándo | Tests que lo fijan (`validador.test.ts`) |
| --- | --- | --- |
| `configuracion` | Falta el tenant o la audiencia. | `configuracionVaciaRechazaSinConsultarClaves` |
| `formato` | Token vacío, sin tres partes, cabecera ilegible; `exp` o `nbf` que no son números finitos. | `tokenMalFormadoDaError`, `fechaNoFinitaDaError`, `fechaQueNoEsNumeroDaError` |
| `algoritmo` | `alg` distinto de `RS256`. | `hs256DaErrorSinConsultarClaves`, `algNoneDaErrorSinConsultarClaves` |
| `clave` | Sin `kid`, o ninguna clave del JWKS con ese `kid`. | `sinKidDaErrorSinConsultarClaves`, `kidDesconocidoDaError`, `jwksDeEntraSinLaClaveDaErrorDeClave` |
| `firma` | La firma no corresponde a la clave. | `firmaDeOtraClaveConElMismoKidDaError` |
| `jwks` | El JWKS de Entra no responde o no se puede leer. Es un fallo del servidor: va al log como aviso, con el tipo del error. | `jwksInaccesibleDaError`, `jwksDeEntraInaccesibleDaErrorDeJwks` |
| `falta_claim` | Falta una claim obligatoria, vale `null` o `aud` está vacía. | `faltaClaimObligatoriaDaError`, `claimObligatoriaNulaEsClaimQueFalta`, `audienciaVaciaEsClaimQueFalta` |
| `aun_no_valido` | `iat` o `nbf` más de 60 s en el futuro. | `aunNoValidoDaError`, `nbfEnElFuturoDaError`, `iatEnElFuturoDaError` |
| `caducado` | `exp` más de 60 s en el pasado. | `caducadoDaError` |
| `emisor` | `iss` de otro tenant o v1. | `otroTenantDaError`, `emisorV1DaError` |
| `audiencia` | `aud` distinta de `GESTOR_CLIENT_ID`, o en una lista. | `audienciaIncorrectaDaError`, `audienciaEnListaDaError`, `audienciaEnListaConSoloLaNuestraTambienDaError` |
| `tenant` | `tid` distinto del tenant configurado. | `tidDistintoConEmisorCorrectoDaError` |
| `claims` | Una claim con un tipo que no toca, o `oid` vacío. | `claimsConTipoIncorrectoDanError` |
| `no_valido` | `kid` que no es cadena, `sub` o `jti` que no son cadenas, `iat` que no es número; cualquier otro error de `jose`. | `kidQueNoEsCadenaDaErrorSinConsultarClaves`, `subOJtiQueNoSonCadenaDanError` |
| `inesperado` | Cualquier otro fallo. También rechaza el token y va al log como aviso del servidor. | `errorInesperadoTambienRechaza` |

`validar` captura cualquier fallo, apunta el motivo y lanza un `ErrorToken` nuevo **fuera** del `catch`, para no
encadenar el error original, que podría llevar el token. El test `elErrorNoContieneElToken` comprueba que ni el
mensaje, ni la pila, ni `inspect`, ni el JSON del error, ni el log contienen el token, su carga o su firma, y que
`cause` está vacío.

## La caducidad en `/mcp`: el SDK no da margen

El validador acepta un token hasta 60 segundos después de su `exp`. En `/mcp`, sin embargo, el verificador entrega
`expiresAt` al SDK, y `requireBearerAuth` rechaza el token en cuanto `expiresAt` es menor que la hora actual, sin
margen, con 401 «Token has expired».

| Momento del token | `/mcp` | `POST /bandeja` |
| --- | --- | --- |
| Antes de `exp`. | Vale. | Vale. |
| Entre `exp` y 60 s después. | 401 «Token has expired» (lo decide el SDK; no queda línea en el log del gestor). | Vale. |
| Más de 60 s después de `exp`. | 401 «Token no válido» (`caducado` en el log). | 401 «Token de acceso no válido». |

El margen de `nbf` e `iat` sí se aplica igual en las dos rutas. El gestor de Python no rellena la caducidad en su
verificador, así que allí `/mcp` también tiene los 60 s. La diferencia hace al gestor de TypeScript más estricto,
no más permisivo; está recogida en
[11. Equivalencias con el gestor de Python](11-equivalencias-con-python.md#las-diferencias-que-quedan). Ningún test
del repositorio fija este caso.

## Cómo se prueba sin Entra: claves falsas

Los tests no hablan con Entra. Firman sus propios tokens con una clave RSA generada en el momento y le dan al
validador un JWKS falso con la clave pública. Todo está en [`pruebas/claves.ts`](../pruebas/claves.ts):

| Función | Qué hace |
| --- | --- |
| `crearClaveDePrueba(kid)` | Genera un par RSA de 2048 bits con su `kid` (por defecto, `clave-prueba`). |
| `jwksFalso(...claves)` | Un `JWTVerifyGetKey` que sustituye al JWKS de Entra: devuelve la clave pública con ese `kid` o lanza `JWKSNoMatchingKey`, como `createRemoteJWKSet`, y cuenta cuántas veces se consulta. |
| `firmarToken(clave, claims, cabecera)` | Firma con RS256 y el `kid` de la clave; la cabecera extra puede cambiarlo o quitarlo. |
| `claimsEntra(opciones)` | Las claims de un token de acceso v2 de Entra. Por defecto, un token delegado para la API; con `scp: null` y `roles`, uno de aplicación; `extra` añade o pisa claims tal cual. |

Los identificadores (tenant, client ids, `oid`, grupos) son constantes ficticias del propio fichero. El validador
recibe el JWKS falso por su tercer parámetro, sin tocar nada más:

```ts
export function validadorDePrueba(clave: ClaveDePrueba): ValidadorEntra {
  return new ValidadorEntra(TENANT, CLIENTE_GESTOR, { jwks: jwksFalso(clave) });
}
```

```mermaid
flowchart LR
    K["crearClaveDePrueba<br/>RSA 2048 y kid"] --> J["jwksFalso<br/>clave pública"]
    K --> F["firmarToken<br/>con claimsEntra"]
    J --> V["ValidadorEntra<br/>con jwks inyectado"]
    F --> T["Token de prueba"]
    T --> V
    V --> R["Identidad o ErrorToken<br/>con su motivo"]
    V --> A["crearApp con validador<br/>tests de /mcp y /bandeja"]
```

- [`validador.test.ts`](../src/identidad/validador.test.ts) tiene 85 casos, contando cada fila de `it.each`.
  Espía `createRemoteJWKSet` con `vi.mock("jose")` para comprobar la URL, la caché y el plazo del JWKS real sin
  red, y firma «en crudo» con WebCrypto (`firmarEnCrudo`) los tokens que `jose` no deja firmar: fechas `1e400`, un
  `kid` numérico o una clave de 1024 bits.
- Los tests de `/mcp` y de la bandeja construyen la app con `validador: validadorDePrueba(clave)` y firman con
  `tokenAgente` y `tokenPersona`.

### El servidor de pruebas con `JWKS_PRUEBAS`

La prueba de interoperabilidad con el cliente de Python, que vive en `expedientes-ia`, arranca el gestor de
verdad con [`src/servidor-pruebas.ts`](../src/servidor-pruebas.ts). Cambia solo dos cosas: el JWKS, que lee de un
fichero, y el embebedor, que devuelve siempre el mismo vector. El resto de la validación es la de siempre:

```ts
  const validador = new ValidadorEntra(ajustes.entraTenantId, ajustes.gestorClientId, {
    jwks: createLocalJWKSet(jwksDelFichero()),
  });
```

- `JWKS_PRUEBAS` es la ruta de un JSON con las claves públicas de quien firma los tokens de prueba; sin ella, no
  arranca.
- No arranca con `NODE_ENV=production`, solo trabaja contra una base cuyo nombre contiene «test»
  (`comprobarBaseDeTest`) y no se compila a `dist/`, así que no llega a la imagen de Docker.

Cómo se lanza esa prueba está en
[10. Calidad, tests y CI](10-calidad-tests-y-ci.md#la-prueba-de-interoperabilidad-con-el-cliente-de-python).

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`src/identidad/validador.ts`](../src/identidad/validador.ts) | `ValidadorEntra`, `verificarTokenGestor`, `ErrorToken`, `Identidad`, `jwksDeEntra` y las constantes `CLAIMS_OBLIGATORIAS`, `MARGEN_RELOJ_SEGUNDOS`, `CACHE_JWKS_MS` y `PLAZO_JWKS_MS`. |
| [`src/app.ts`](../src/app.ts) | La instancia del validador en `crearApp` y el `verificador` que entrega `expiresAt` y el `Llamante` al SDK. |
| [`src/bandeja.ts`](../src/bandeja.ts) | `identidadConAmbito`: la cabecera, la validación y el ámbito en `POST /bandeja`. |
| [`src/mcp/llamante.ts`](../src/mcp/llamante.ts) | El `Llamante`: agente o persona según el rol o el ámbito. |
| [`src/config.ts`](../src/config.ts) | `ENTRA_TENANT_ID`, `GESTOR_CLIENT_ID` y `API_CLIENT_ID`. |
| [`src/servidor-pruebas.ts`](../src/servidor-pruebas.ts) | El arranque de pruebas con el JWKS de `JWKS_PRUEBAS`. |
| [`pruebas/claves.ts`](../pruebas/claves.ts) | Clave RSA de prueba, JWKS falso, `firmarToken` y `claimsEntra`. |
| [`pruebas/apoyo-gestor.ts`](../pruebas/apoyo-gestor.ts) | `tokenAgente`, `tokenPersona` y `validadorDePrueba`. |
| [`src/identidad/validador.test.ts`](../src/identidad/validador.test.ts) | Las reglas del validador y de `verificarTokenGestor`, y que el token no aparece en errores ni en el log. |

<!-- navegacion -->

---

[← 4. El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md) · [Índice](README.md) · [6. La bandeja y la extracción del texto →](06-bandeja-y-extraccion.md)
