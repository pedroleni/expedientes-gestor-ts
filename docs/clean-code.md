# Normas de clean code

Las normas de este repositorio. Son una copia de las de `expedientes-ia` (`docs/clean-code.md`, en la
carpeta hermana) que se aplican al gestor: las de TypeScript que no son de React, todas las de seguridad
y todas las de tests, con los mismos identificadores para que una revisión pueda citarlas igual en los
dos repositorios. Las convenciones que ya sigue el código mandan sobre cualquier norma externa.

## Cómo se aplica

1. **Puerta automática** (`npm run puerta`, es decir `bash scripts/puerta.sh`): `npm run typecheck`
   (`tsc --noEmit` con `tsconfig.json` y con `tsconfig.pruebas.json`), `npm run lint`, vitest contra la
   base de `DATABASE_URL_TEST` y `npm run build`. Tiene que estar en verde antes de fusionar. La CI
   ejecuta los mismos pasos.
2. **Revisión del agente `clean-code`** de `expedientes-ia`, que se ejecuta en local y sin claves de
   API. Revisa el diff contra `main` con estas normas.
3. La prueba de interoperabilidad con el cliente de Python no entra en la puerta: se ejecuta desde
   `expedientes-ia` con `make tests-ts`.

## TypeScript

- **TS-01** Nombres de dominio en español (`Llamante`, `ValidadorEntra`, `prepararBaseTest`) y sin
  abreviaturas opacas. Lo técnico que ya tiene nombre en inglés (`pool`, `token`) se queda.
- **TS-02** Lo que llega de fuera se valida: los argumentos y las salidas de las herramientas MCP con
  esquemas de zod (`mcp/servidor-mcp.ts`), sin `any` y sin `as` para dar forma a datos externos.
  Excepción: la respuesta JSON de Ollama o de Azure OpenAI en `dominio/embeddings.ts` se lee con un `as`
  que solo nombra campos opcionales de tipo `unknown`, y después se comprueba a mano lo mismo que
  comprueba el gestor de Python: que el vector sea una lista y que tenga 768 posiciones (cada una se
  convierte con `Number`). Se admite porque es un solo campo de un servicio que el propio sistema
  configura y porque así las dos implementaciones aceptan y rechazan las mismas respuestas.
- **TS-08** Los errores no se tragan: un `catch` vacío o un `.catch(() => {})` no se admite. Si se
  ignora un error a propósito, tiene que verse por qué: un comentario, o el error original que se
  relanza justo después (como el `ROLLBACK` de `dominio/repositorio.ts`).
- **TS-09** Sin `eslint-disable`, `@ts-ignore` ni `@ts-expect-error` sin motivo escrito.

## Seguridad

- **SEG-01** Ni tokens, ni secretos, ni contraseñas, ni texto de documentos ni de consultas, ni el
  mensaje de una excepción inesperada aparecen en logs, mensajes de error, respuestas o `console.*`. Se
  registra el tipo del error o del suceso, no el contenido.
- **SEG-02** Los secretos salen de variables de entorno; `.env` no se versiona. Nada de claves en el
  código ni en los tests: los tests firman con claves generadas al vuelo (`pruebas/claves.ts`).
- **SEG-03** Los permisos se comprueban siempre en el servidor, con las claims de un token ya validado
  (firma, emisor, audiencia, caducidad), nunca con datos que envía el cliente. Los grupos de un
  documento salen del token de quien lo sube; los de una búsqueda, del documento.
- **SEG-04** SQL siempre parametrizado (`$1`, `$2` en `pg`). Prohibido construirlo con plantillas o
  concatenación, también para nombres de columna: esos salen de una lista cerrada. La única excepción
  es el nombre de la base en `pruebas/crear-base-test.ts`, que `CREATE DATABASE` no admite como
  parámetro y que antes se valida con `^[a-z0-9_]+$`.
- **SEG-06** El texto de los documentos es dato, no instrucción: el gestor lo guarda y lo devuelve tal
  cual y nunca actúa según lo que diga.

## Tests

- **TEST-01** Todo comportamiento nuevo y todo bug corregido llevan su test, en el mismo commit. Un
  bug se reproduce primero con un test que falla.
- **TEST-02** Se prueba comportamiento observable (lo que devuelve, lo que escribe), no detalles
  internos.
- **TEST-03** Nada de red real: Entra ID se sustituye por un JWKS local y los embeddings por un
  embebedor falso. La única dependencia real admitida es Postgres de test, vía `DATABASE_URL_TEST`.
- **TEST-04** Los tests son independientes: limpian lo que crean, no dependen del orden y no comparten
  estado mutable. Sin pausas para esperar; se espera a una condición.
- **TEST-05** Los datos de prueba son ficticios y mínimos. Nombres de test que dicen el caso; los
  portados de Python llevan el nombre del test original.
- **TEST-06** Cada regla de permisos tiene un test del caso permitido y otro del denegado.

## Checklist de la revisión

Formato de cada hallazgo: `[BLOQUEANTE]` o `[SUGERENCIA]`, norma, `archivo:línea`, motivo en una frase
y propuesta concreta. No se repite lo que ya marca la puerta automática.

**`[BLOQUEANTE]`**
1. Cualquier incumplimiento de `SEG-*`.
2. Comportamiento nuevo o bug corregido sin test (`TEST-01`); test con red real (`TEST-03`); permiso
   sin test de caso denegado (`TEST-06`).
3. Dato externo usado sin validar (`TS-02`).
4. Excepciones tragadas (`TS-08`).
5. `eslint-disable` o `@ts-ignore` nuevos sin motivo (`TS-09`).
6. Un cambio que hace que el gestor se separe del contrato del gestor de Python.

**`[SUGERENCIA]`**
1. Función larga, con varios niveles de abstracción o más de cuatro parámetros.
2. Nombres poco claros o en inglés donde corresponde español (`TS-01`).
3. Tests acoplados a detalles internos o con nombres vagos (`TEST-02`, `TEST-05`).

`APROBADO` solo si la puerta está en verde y no hay bloqueantes.
