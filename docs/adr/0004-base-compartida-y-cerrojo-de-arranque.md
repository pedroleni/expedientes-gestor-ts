# 0004. Base compartida en local y cerrojo de arranque

## Estado

Aceptada.

## Contexto

En local, el gestor de TypeScript sustituye al de Python dentro de la pila de `expedientes-ia`: la API, el worker y el gestor
usan el mismo Postgres y la misma base. Las tres piezas preparan el esquema al arrancar y suelen arrancar a la vez. Sin
coordinación, dos procesos ejecutando a la vez `CREATE EXTENSION` o `CREATE TABLE IF NOT EXISTS` pueden chocar entre sí.

## Decisión

- **En local comparte el Postgres y la base de `expedientes-ia`.** No tiene su propia pila: lee `DATABASE_URL` como los demás.
- **Aplica su propio `sql/gestor.sql`**, idempotente (`CREATE ... IF NOT EXISTS`), que es la parte del esquema `gestor` de
  `backend/sql/001_esquema.sql` de `expedientes-ia`. La ruta se puede cambiar con `ESQUEMA_SQL` (la imagen la fija en `/app/sql/gestor.sql`).
- **Lo hace bajo un cerrojo consultivo de Postgres** con la misma clave que la API y el worker, `CLAVE_CERROJO_ARRANQUE`
  (73 102 026, la de `backend/src/expedientes/db.py` en `expedientes-ia`). `conCerrojoDeArranque` (en `src/db.ts`) lo toma en
  una conexión propia, fuera del pool, y `arrancar` (en `src/arranque.ts`) ejecuta `aplicarEsquema` dentro.
- **Espera con `pg_try_advisory_lock` y pausas** de 200 ms (`PAUSA_CERROJO_MS`), hasta 60 s (`PLAZO_CERROJO_MS`); nunca con
  `pg_advisory_lock`. Una sentencia bloqueada esperando el cerrojo mantiene abierta su instantánea y reabriría el interbloqueo
  con el `CREATE INDEX CONCURRENTLY` del checkpointer de LangGraph, que preparan la API y el worker bajo el mismo cerrojo. Si
  pasa el plazo, el arranque falla con un mensaje claro.
- **En un despliegue real tendría su propia base**: el esquema `gestor` no se compartiría con nadie. Hoy no existe ese
  despliegue: en Azure solo corre el gestor de Python, e `infra/main.bicep` de `expedientes-ia` le pasa la misma `DATABASE_URL`
  que a la API y al worker.

## Consecuencias

Positivas:

- Los tres procesos arrancan a la vez sin pisarse y sin interbloqueos.
- El esquema es idempotente: arrancar sobre una base ya preparada no cambia nada.
- En local se prueba el gestor TypeScript con los mismos datos que usa el de Python.

Negativas y costes aceptados:

- **El esquema está escrito dos veces** (`sql/gestor.sql` y `backend/sql/001_esquema.sql`): un cambio en esas tablas hay que
  hacerlo en los dos ficheros.
- La clave del cerrojo está copiada a mano: si cambia en Python, hay que cambiarla aquí.
- Este repositorio no trae su propia pila: en local necesita el Postgres con pgvector de `expedientes-ia` (la CI levanta el suyo).
- Si un proceso se queda con el cerrojo, los demás esperan hasta 60 s y después fallan al arrancar.

## Alternativas consideradas

- **Una base propia también en local.** Aísla, pero obliga a duplicar los datos de demostración y a mantener otra pila.
- **Sin cerrojo.** Puede fallar de forma intermitente cuando los tres arrancan a la vez.
- **`pg_advisory_lock` bloqueante.** Más sencillo, pero reabre el interbloqueo descrito arriba.
- **Migraciones con una herramienta aparte.** Añade una pieza más para un esquema pequeño e idempotente.

## Esquema

```mermaid
sequenceDiagram
    participant G as Gestor TypeScript
    participant A as API o worker
    participant P as Postgres
    G->>P: pg_try_advisory_lock con la clave común
    A->>P: pg_try_advisory_lock con la misma clave
    P-->>G: conseguido
    P-->>A: no conseguido
    G->>P: ejecuta sql/gestor.sql idempotente
    G->>P: pg_advisory_unlock
    A->>P: reintenta tras una pausa de 200 ms
    P-->>A: conseguido
    A->>P: aplica su esquema
```

[Volver a las decisiones](../12-decisiones-y-limitaciones.md)
