# 0001. El mismo contrato que el gestor de Python

## Estado

Aceptada.

## Contexto

Este repositorio es una segunda implementación del gestor documental de
[`expedientes-ia`](https://github.com/pedroleni/expedientes-ia/blob/main/docs/17-gestor-en-typescript.md). La API y el agente no
la distinguen de la de Python: hablan con el gestor por `POST /bandeja` y por las cuatro herramientas MCP de `/mcp`, con un token de
Entra ID, y comparten el esquema `gestor` de Postgres. La web no llega nunca al gestor. Si las dos implementaciones se separan, el sistema se comporta distinto según
cuál esté activa. Hace falta decidir cuál manda cuando no coinciden.

## Decisión

- **El gestor de Python es la fuente de verdad del contrato.** Este servidor cumple lo que el cliente real del agente
  (`ClienteGestorMCP`, de `expedientes-ia`) espera: las mismas rutas, los mismos códigos de estado, los mismos textos
  de error de la bandeja (`MENSAJES_422` en `src/bandeja.ts`) y de las herramientas (`permiso_denegado`,
  `documento_no_encontrado`, `ya_archivado_en_otro_expediente`, en `src/mcp/servidor-mcp.ts`) y los mismos campos de salida.
- **Si algo no cuadra con el cliente de Python, se corrige este servidor**, no el cliente.
- **Un cambio de contrato se hace en los dos repositorios**, en la misma tarea: la herramienta, el código de estado o el
  texto de error nuevos tienen que existir en `expedientes-ia` y aquí. El esquema `gestor` también está escrito dos veces
  (`sql/gestor.sql` aquí y `backend/sql/001_esquema.sql` en `expedientes-ia`).
- **Las diferencias toleradas** son las que no cambian lo que un cliente del sistema decide, y están todas en
  [el apartado 11](../11-equivalencias-con-python.md). Las que puede notar un cliente son estas:

| Dónde | Python | TypeScript |
| --- | --- | --- |
| Caducidad (`exp`) en `/mcp` | Vale el margen de 60 s del validador. | Sin margen: el SDK rechaza el token en cuanto pasa `exp`. |
| Excepción inesperada en una herramienta | Texto genérico del SDK y la traza en el log. | `error_interno` y solo el tipo del error en el log. |
| Cabecera `Authorization` en `/mcp` | Todo lo que va tras «Bearer » es el token. | `cabeceraBearerEstricta` exige `Bearer <token>` sin más espacios; el resultado es el mismo (401). |
| Textos de error HTTP | Los de FastAPI y Starlette. | Los del SDK de TypeScript, Express y `errorInesperado`, con los mismos códigos de estado. |

Donde hay diferencia, TypeScript es más estricto o solo cambia un texto que ningún cliente lee.

## Consecuencias

Positivas:

- Cambiar de implementación no toca la API, el agente ni la web.
- Cada ambigüedad del contrato sale a la luz al tener que cumplirlo dos veces.
- Hay una regla clara para resolver un desacuerdo: manda el cliente de Python.

Negativas y costes aceptados:

- Un cambio de contrato cuesta el doble: dos repositorios, dos PR.
- Nada obliga a mantenerlos sincronizados salvo la prueba de interoperabilidad de `expedientes-ia`, que no está en ninguna CI.
- Este servidor no puede «mejorar» el contrato por su cuenta, aunque vea un fallo en el de Python: tiene que cambiarlo en los dos.

## Alternativas consideradas

- **Que el contrato lo defina el servidor de TypeScript.** Obligaría a tocar el cliente del agente para cada diferencia.
- **Un contrato formal compartido (OpenAPI o un esquema de las herramientas) generado por una de las partes.** Es más
  limpio, pero añade una pieza común y un paso de generación; hoy esa función la cumple el cliente real usado como prueba,
  que se ejecuta a mano.
- **Aceptar que diverjan.** Se pierde la razón de tener dos implementaciones: demostrar que el contrato no depende del lenguaje.

## Esquema

```mermaid
flowchart LR
    cliente["Cliente de Python<br/>ClienteGestorMCP"] -->|"manda el contrato"| ts["Este servidor<br/>Node y TypeScript"]
    cliente --> py["Gestor de Python<br/>fuente de verdad"]
    ts --> dif{"¿Algo no cuadra?"}
    dif -->|"sí"| arreglo["Se corrige este servidor"]
    dif -->|"cambio de contrato"| ambos["Se cambia en los<br/>dos repositorios"]
```

[Volver a las decisiones](../12-decisiones-y-limitaciones.md)
