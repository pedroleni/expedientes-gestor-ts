# 0003. Validar el token con jose y reglas propias

## Estado

Aceptada.

## Contexto

El gestor es la frontera de confianza del sistema: decide los permisos con lo que dice el token de Entra ID. El de Python
valida con PyJWT y unas reglas concretas (algoritmo, claims obligatorias, emisor, audiencia, tenant, fechas con margen). Este
servidor tiene que aceptar y rechazar los mismos tokens. `jose` es la librería habitual de JWT en Node, pero sus valores por
defecto son más permisivos que los de PyJWT: por ejemplo, acepta `aud` como lista y no mira si `iat` está en el futuro.

## Decisión

`ValidadorEntra` (en `src/identidad/validador.ts`) usa `jose` solo para lo que hace bien y quiere un fallo cerrado en lo demás:

- `createRemoteJWKSet` con el JWKS de Entra del tenant, con caché de cinco minutos (`CACHE_JWKS_MS`) y plazo de diez segundos
  (`PLAZO_JWKS_MS`), como el `PyJWKClient` de Python.
- `jwtVerify` con `algorithms: ["RS256"]`, `requiredClaims` y `clockTolerance` de 60 segundos.
- **Las reglas de las claims, en código propio**, para coincidir con PyJWT: claims obligatorias (`exp`, `iat`, `nbf`, `iss`,
  `aud`, `tid`, `oid`) y una con valor `null` cuenta como ausente; `iat` y `nbf` no pueden estar en el futuro más allá del
  margen; `iss` exacto; `aud` una cadena igual a la audiencia, no una lista; `tid` igual al tenant; `sub` y `jti`, si vienen,
  son cadenas. El `scp` se parte con los blancos de `str.split()` de Python (`BLANCOS_DE_PYTHON`), no con los de `\s`.
- `verificarTokenGestor` añade lo del gestor: exige ámbitos o roles, y un token de aplicación solo vale si lo pidió la API
  (`azp` igual a `API_CLIENT_ID`).
- Los errores llevan un mensaje genérico (`MENSAJE_TOKEN_NO_VALIDO`) y un `motivo` interno de una lista cerrada para el log y
  los tests. El token no aparece nunca.

## Consecuencias

Positivas:

- Los dos validadores aceptan y rechazan los mismos tokens; cada motivo de rechazo tiene su test en
  `src/identidad/validador.test.ts`. La excepción es la caducidad en `/mcp`, que el SDK decide sin margen
  ([ADR 0001](0001-mismo-contrato-que-python.md)).
- La criptografía (firma, JWKS, caché) la hace una librería mantenida; solo las reglas son código propio.
- Se ve en un único fichero qué se exige a un token.

Negativas y costes aceptados:

- Las reglas propias hay que mantenerlas a mano si cambia PyJWT o el comportamiento de Entra.
- Hay código que imita detalles de Python (los blancos de `str.split()`, el `null` como ausente) que a primera vista parecen
  caprichos; están comentados en el fichero.
- Es más código que usar un verificador ya hecho.

## Alternativas consideradas

- **MSAL Node o `passport-azure-ad`.** MSAL Node sirve para obtener tokens, no para validar los que llegan;
  `passport-azure-ad` valida tokens dentro de Passport, con sus propias reglas. Ninguno está pensado para reproducir regla a
  regla las de PyJWT, que es lo que hace falta aquí, y los dos añaden dependencias que el gestor no necesita.
- **Solo el verificador del SDK de MCP.** `requireBearerAuth` necesita un verificador que le diga si el token vale: no valida
  firmas por sí solo. En este servidor se le pasa `verificador` (en `src/app.ts`), que llama a `verificarTokenGestor`; la
  validación en sí es la de `ValidadorEntra`.
- **`jose` con sus valores por defecto.** Aceptaría tokens que el gestor de Python rechaza.
- **Decodificar sin verificar la firma.** Descartada: sería saltarse la frontera de confianza.

## Esquema

```mermaid
flowchart TD
    token["Token Bearer"] --> jose["jose<br/>firma RS256, JWKS y claims obligatorias"]
    jose -->|"no"| no["ErrorToken<br/>Token no válido"]
    jose -->|"sí"| reglas["Reglas propias<br/>fechas, iss, aud, tid, sub y jti"]
    reglas -->|"no"| no
    reglas -->|"sí"| ident["Identidad"]
    ident --> gestor["verificarTokenGestor<br/>ámbitos o roles, azp de la API"]
    gestor -->|"no"| nulo["null: 401"]
    gestor -->|"sí"| ok["Llamante"]
```

[Volver a las decisiones](../12-decisiones-y-limitaciones.md)
