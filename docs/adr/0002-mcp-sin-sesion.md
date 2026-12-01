# 0002. Servidor MCP sin sesión

## Estado

Aceptada.

## Contexto

El transporte Streamable HTTP del SDK de MCP admite sesiones: el servidor da un identificador de sesión y guarda el estado de
cada una. El cliente del agente (`ClienteGestorMCP`, de `expedientes-ia`) abre una conexión nueva por cada llamada a una
herramienta, así que no reutiliza ninguna sesión. Las herramientas del gestor tampoco guardan estado entre llamadas: cada una
decide con el token de la petición y con lo que hay en Postgres.

## Decisión

`manejadorMcp`, en `src/app.ts`, atiende cada `POST /mcp` con un servidor y un transporte nuevos:

```ts
const servidor = crearServidorMcp(deps);
const transporte = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
```

Al cerrarse la respuesta se cierran los dos (`respuesta.on("close", ...)`). `sessionIdGenerator: undefined` desactiva las
sesiones y `enableJsonResponse: true` responde con JSON en lugar de abrir un flujo de eventos. Como no hay sesión, `GET` y
`DELETE` sobre `/mcp` responden 405 con `Allow: POST` (`metodoNoPermitido`): no hay flujo que abrir ni sesión que cerrar. El 405
llega después de las demás barreras: sin un token válido es 401, y con un `Host` no permitido, 421.

`crearServidorMcp` (en `src/mcp/servidor-mcp.ts`) construye el `McpServer` con sus cuatro herramientas en cada llamada. El
pool de Postgres y el embebedor se crean una vez y se pasan como dependencias, así que lo que se rehace por petición es solo el
objeto del servidor, no las conexiones.

## Consecuencias

Positivas:

- **Escala sin estado.** Cualquier réplica atiende cualquier petición; no hace falta afinidad de sesión ni un almacén
  compartido de sesiones.
- Es lo mismo que hace el cliente de Python, una conexión por llamada.
- No hay sesiones que caduquen, se pierdan en un reinicio o haya que limpiar.
- El `Llamante` sale del token de cada petición: no hay identidad guardada que pueda quedar desfasada.

Negativas y costes aceptados:

- Se crea y se registra el servidor con sus cuatro herramientas en cada petición. Es un coste pequeño, pero no es nulo.
- Sin sesión no hay notificaciones del servidor al cliente ni flujos largos: este gestor no los necesita.
- Un cliente MCP que espere abrir un flujo de eventos con `GET` recibe 405.

## Alternativas consideradas

- **Servidor MCP con sesiones.** El SDK lo permite, pero obligaría a guardar y cerrar el estado de cada sesión, y a decidir
  qué pasa con varias réplicas. El cliente real no lo aprovecha.
- **Un único servidor y un único transporte compartidos.** El SDK instalado no lo permite: un transporte sin sesión lanza un
  error si atiende una segunda petición, y un servidor solo se conecta a un transporte a la vez. Crear los dos por petición es
  la forma de usar el modo sin sesión.
- **Respuesta en flujo de eventos (SSE).** Sin sesión y con respuestas cortas de una sola herramienta no aporta nada.

## Esquema

```mermaid
sequenceDiagram
    participant C as Cliente MCP
    participant E as Express
    participant S as McpServer nuevo
    participant T as Transporte nuevo
    C->>E: POST /mcp con Bearer
    E->>S: crearServidorMcp
    E->>T: sessionIdGenerator undefined
    E->>S: connect
    E->>T: handleRequest
    T-->>C: respuesta JSON
    E->>S: close al cerrar la respuesta
    E->>T: close al cerrar la respuesta
    C->>E: GET o DELETE /mcp
    E-->>C: 405 Allow POST
```

[Volver a las decisiones](../12-decisiones-y-limitaciones.md)
