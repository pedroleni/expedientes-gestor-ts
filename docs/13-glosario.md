# 13. Glosario

Los términos que usa esta documentación y el código, en orden alfabético, con una definición breve y el apartado donde se explican con detalle. Es para quien llega sin conocer Entra ID, MCP o pgvector y se encuentra la palabra a media lectura. Los términos que son nombre de una claim, de un campo o de una clase van entre comillas de código.

## A

**Agente.** El cliente que llama a las herramientas MCP en nombre del sistema, con un token de aplicación de la API y el rol `Documentos.Leer`. Lee, busca y describe, pero nunca archiva. En el código, `Llamante.esAgente`. Ver [El `Llamante`](04-servidor-mcp-y-herramientas.md#el-llamante-quién-llama-según-el-token) y [La identidad del agente solo lee](08-seguridad.md#la-identidad-del-agente-solo-lee).

**Ámbito (scope).** Permiso que una aplicación pide a Entra ID en nombre de una persona y que viaja en la claim `scp`. Aquí cuenta uno: `Documentos.Gestionar`, el que hace de quien llama una persona, que puede subir a la bandeja y leer, describir y archivar dentro de sus grupos. Ver [Dos identidades, un solo validador](05-identidad-y-token.md#dos-identidades-un-solo-validador).

**`aud` (audiencia).** Claim que dice para qué aplicación se emitió el token. `ValidadorEntra` exige que sea igual, como cadena, al client id del gestor; una lista, aunque solo contenga el valor correcto, se rechaza. Ver [Las claims, con las reglas de PyJWT](05-identidad-y-token.md#las-claims-con-las-reglas-de-pyjwt).

**`azp`.** Claim con el client id de la aplicación que pidió el token. En `/mcp`, el gestor solo acepta un token de aplicación si su `azp` es el client id de la API. Ver [Lo que el gestor exige además](05-identidad-y-token.md#lo-que-el-gestor-exige-además-verificartokengestor).

## B

**Bandeja.** Donde caen los documentos recién subidos, antes de archivarse en un expediente. Es también la ruta `POST /bandeja`, por la que la API sube un PDF. En la base, un documento sin archivar tiene el estado `bandeja`. Ver [La bandeja y la extracción del texto](06-bandeja-y-extraccion.md#qué-es-la-bandeja).

**Base de test.** Base de Postgres cuyo nombre contiene «test» (por defecto, `expedientes_test_ts`), la única contra la que los tests y el servidor de pruebas trabajan. `comprobarBaseDeTest` lo exige antes de vaciar nada o de aceptar tokens falsos. Ver [La base de test](07-datos-y-persistencia.md#la-base-de-test).

## C

**Candidato.** Expediente que devuelve `buscar_expedientes` como destino posible de un documento, con su `puntuacion`: 1 si coincide por número de procedimiento o NIF y, si no, la similitud entre la consulta y el resumen. Una búsqueda devuelve hasta cinco. Ver [La búsqueda de expedientes](07-datos-y-persistencia.md#la-búsqueda-de-expedientes).

**Cerrojo consultivo (advisory lock).** Cerrojo de Postgres que no protege ninguna fila: los procesos lo piden para coordinarse. Aquí serializa la preparación del esquema al arrancar (`conCerrojoDeArranque`, con `pg_try_advisory_lock` en bucle con pausas), porque la API, el worker y el gestor pueden arrancar a la vez. Ver [El esquema bajo un cerrojo consultivo](07-datos-y-persistencia.md#el-esquema-bajo-un-cerrojo-consultivo) y el ADR [0004](adr/0004-base-compartida-y-cerrojo-de-arranque.md).

**CI.** Integración continua: en este repositorio, el flujo de GitHub Actions que repite la puerta en cada pull request y en cada push a `main`. Ver [La CI y en qué se parece a la puerta](10-calidad-tests-y-ci.md#la-ci-y-en-qué-se-parece-a-la-puerta).

**Claim.** Cada dato que lleva un token JWT: quién es la persona (`oid`), para quién es el token (`aud`), sus permisos (`scp`, `roles`), etc. Ver [Las claims, con las reglas de PyJWT](05-identidad-y-token.md#las-claims-con-las-reglas-de-pyjwt).

**Contrato.** Lo que ven los demás servicios del gestor: las rutas, los códigos de estado, los mensajes de la bandeja, los textos de error de las herramientas, los nombres y esquemas de las herramientas, el token que exige y el esquema `gestor` de Postgres. Es el mismo que el del gestor de Python, con las diferencias toleradas del apartado 11. Ver [El contrato en cuatro puntos](01-vision-general.md#el-contrato-en-cuatro-puntos), [Las diferencias que quedan](11-equivalencias-con-python.md#las-diferencias-que-quedan) y el ADR [0001](adr/0001-mismo-contrato-que-python.md).

## D

**DNS rebinding.** Ataque en el que un dominio del atacante pasa a resolver a una IP interna para que el navegador hable con un servicio local. El servidor MCP se protege, después de validar el token, aceptando solo los `Host` configurados en `GESTOR_HOSTS_PERMITIDOS` (421 si no) y rechazando cualquier cabecera `Origin` (403). Ver [La protección del transporte](04-servidor-mcp-y-herramientas.md#la-protección-del-transporte-hosts-permitidos-y-origin).

## E

**Embedding.** Vector de números que representa el significado de un texto: textos parecidos dan vectores cercanos. Aquí tiene 768 dimensiones y sirve para buscar expedientes por la similitud entre la consulta y su resumen; el gestor solo calcula el de la consulta. Ver [Embeddings: para qué se usan](06-bandeja-y-extraccion.md#embeddings-para-qué-se-usan).

**Entra ID (Microsoft Entra ID).** El servicio de identidad de Microsoft, antes Azure Active Directory. Emite los tokens, guarda las aplicaciones, los roles y los grupos. Ver [Identidad: el token de Entra ID](05-identidad-y-token.md).

**Expediente.** La carpeta de un asunto jurídico: un número de procedimiento, un título, unas partes (con su NIF), un grupo, un resumen con su embedding y los documentos archivados en ella. Ver [`gestor.expedientes`](07-datos-y-persistencia.md#gestorexpedientes).

## G

**Grupo (`groups`).** Grupo de seguridad de Entra ID que representa un equipo. Viaja en la claim `groups` y decide qué ve cada persona: un documento queda visible para los grupos del token de quien lo sube, y cada expediente tiene un grupo. Ver [El `Llamante`](04-servidor-mcp-y-herramientas.md#el-llamante-quién-llama-según-el-token).

## H

**HNSW.** Tipo de índice para buscar vectores cercanos de forma aproximada y rápida. El esquema lo crea con pgvector sobre el embedding del resumen de cada expediente (`expedientes_embedding_hnsw`, con distancia coseno), aunque la búsqueda, que ordena antes por coincidencia exacta, no se apoya en él. Ver [La búsqueda de expedientes](07-datos-y-persistencia.md#la-búsqueda-de-expedientes).

## I

**Idempotente.** Una operación que, repetida, deja el mismo resultado. `archivar_documento` lo es: archivar otra vez en el mismo expediente responde `ya_estaba: true` sin cambiar nada. También lo es el esquema SQL, que se aplica en cada arranque. Ver [El archivado sin duplicados](07-datos-y-persistencia.md#el-archivado-sin-duplicados).

**Identidad gestionada.** Identidad de Entra ID que Azure asigna a un recurso para que se autentique sin secretos. Con `PROVEEDOR_IA=azure`, el gestor la usa a través de `@azure/identity` (`ManagedIdentityCredential` si hay `AZURE_CLIENT_ID_IDENTIDAD`; si no, `DefaultAzureCredential`) para pedir embeddings a Azure OpenAI sin clave. Ver [Embeddings: para qué se usan](06-bandeja-y-extraccion.md#embeddings-para-qué-se-usan) y [Sin claves de Azure](08-seguridad.md#sin-claves-de-azure).

**Interoperabilidad (prueba de).** Comprobación de que el cliente MCP real de Python del agente funciona contra este gestor sin modificarlo: 13 comprobaciones, desde `expedientes-ia` con `make tests-ts`. Ver [La prueba de interoperabilidad](10-calidad-tests-y-ci.md#la-prueba-de-interoperabilidad-con-el-cliente-de-python).

**`iss` (emisor).** Claim con quién emitió el token. Tiene que ser exactamente `https://login.microsoftonline.com/<tenant>/v2.0`; un token v1 se rechaza. Ver [Las claims, con las reglas de PyJWT](05-identidad-y-token.md#las-claims-con-las-reglas-de-pyjwt).

## J

**`jose`.** Librería de JavaScript que verifica la firma de un JWT. El gestor le deja la firma y las claves (JWKS) y aplica él mismo el resto de reglas para que coincidan con las de PyJWT en Python. Ver [Cómo se valida](05-identidad-y-token.md#cómo-se-valida-jose-para-la-firma-reglas-propias-para-las-claims) y el ADR [0003](adr/0003-token-con-jose-y-reglas-propias.md).

**JWKS.** Conjunto de claves públicas con el que se verifica la firma de los tokens. Entra ID lo publica en una dirección de su tenant; el validador lo guarda cinco minutos en caché y espera como mucho diez segundos. En los tests se sustituye por un JWKS local. Ver [La firma y el JWKS](05-identidad-y-token.md#la-firma-y-el-jwks).

## L

**`Llamante`.** Clase que representa quién llama a una herramienta (`oid`, si es aplicación, ámbitos, roles y grupos). Se construye solo desde la identidad que devolvió la validación del token, es inmutable y `llamanteDe` solo acepta una instancia creada por el gestor. Ver [El `Llamante`](04-servidor-mcp-y-herramientas.md#el-llamante-quién-llama-según-el-token).

## M

**MCP (Model Context Protocol).** Protocolo abierto para que un modelo o un agente llame a herramientas de un servidor. El gestor expone cuatro: `leer_documento`, `buscar_expedientes`, `describir_expedientes` y `archivar_documento`. Ver [El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md#qué-hay-en-mcp).

**Multipart.** Formato de petición HTTP que permite enviar un archivo junto con otros campos. `POST /bandeja` recibe el PDF así, en el campo `archivo`, con un máximo de 10 MB, un archivo y diez campos; lo lee `multer`. Ver [Límites y validaciones, uno a uno](06-bandeja-y-extraccion.md#límites-y-validaciones-uno-a-uno).

## N

**NIF.** Número de identificación fiscal de una parte (también los CIF). El gestor lo extrae del texto al recibir el documento, en mayúsculas y sin guiones; en `buscar_expedientes` compara los NIF que recibe, normalizados, con los de las partes de cada expediente. Ver [Los extractores de procedimientos y NIF](06-bandeja-y-extraccion.md#los-extractores-de-procedimientos-y-nif).

**Número de procedimiento.** Identificador de un asunto judicial con la forma `214/2026`. Se extrae del texto del documento y sirve para la coincidencia exacta con un expediente. Ver [Los extractores de procedimientos y NIF](06-bandeja-y-extraccion.md#los-extractores-de-procedimientos-y-nif).

## O

**`oid`.** Claim con el identificador de la persona o de la aplicación en Entra ID. Es obligatoria, y el gestor la guarda como quien subió o archivó un documento. Ver [Las claims, con las reglas de PyJWT](05-identidad-y-token.md#las-claims-con-las-reglas-de-pyjwt).

**On-Behalf-Of (OBO).** Flujo de OAuth 2.0 en el que la API cambia el token de una persona por otro para el gestor, que sigue identificando a esa persona. Es el token delegado. Ver [El recorrido del token](05-identidad-y-token.md#el-recorrido-del-token).

## P

**Paridad.** Que este gestor dé el mismo resultado que el de Python. En el PDF se comprueba con un fichero generado por Python (`pruebas/paridad-pdf.json`): mismos números de procedimiento y NIF, y el mismo texto salvo espacios. Ver [La paridad del PDF](10-calidad-tests-y-ci.md#la-paridad-del-pdf) y el ADR [0005](adr/0005-unpdf-con-paridad-comprobada.md).

**Permiso denegado (`permiso_denegado`).** Error de herramienta, sin ningún dato más, que el gestor devuelve cuando el llamante no puede hacer lo que pide. A una persona se le responde esto aunque el documento no exista, para no revelar si existe. Ver [Los errores](04-servidor-mcp-y-herramientas.md#los-errores-códigos-fijos-y-sin-datos).

**Persona.** Quien llama con un token delegado que trae el ámbito `Documentos.Gestionar`. Lee, describe y archiva solo lo que pertenece a sus grupos. En el código, `Llamante.esPersona`. Ver [El `Llamante`](04-servidor-mcp-y-herramientas.md#el-llamante-quién-llama-según-el-token).

**pgvector.** Extensión de Postgres que añade el tipo `vector` y operadores de distancia. Guarda el embedding del resumen de cada expediente (`vector(768)`) y permite ordenar por similitud coseno. Ver [El esquema `gestor`](07-datos-y-persistencia.md#el-esquema-gestor).

**Puerta.** El conjunto de comprobaciones automáticas que tiene que estar en verde antes de fusionar: tipos, lint, tests y build. Se ejecuta con `npm run puerta`. Ver [La puerta de calidad paso a paso](10-calidad-tests-y-ci.md#la-puerta-de-calidad-paso-a-paso).

## R

**Recurso protegido.** En OAuth, el servicio que exige un token para atender una petición; aquí, `/mcp`. El gestor publica sus metadatos (RFC 9728) en `/.well-known/oauth-protected-resource/mcp`, con la URL de recurso por defecto, para que un cliente descubra de quién tiene que pedir el token. Ver [Los metadatos del recurso protegido](04-servidor-mcp-y-herramientas.md#los-metadatos-del-recurso-protegido).

**Rol de aplicación.** Permiso definido en una aplicación de Entra ID que viaja en la claim `roles`. Aquí, `Documentos.Leer`, el que trae el token de aplicación de la API con el que llama el agente. Ver [Dos identidades, un solo validador](05-identidad-y-token.md#dos-identidades-un-solo-validador).

**`roles`.** Claim con los roles de aplicación del token. Para el gestor solo cuentan en un token de aplicación (sin `scp`); un token delegado puede traerlos, pero no le dan nada. Ver [La identidad que sale](05-identidad-y-token.md#la-identidad-que-sale).

**RS256.** Algoritmo de firma de los tokens de Entra ID: RSA con SHA-256. Es el único que acepta el validador; la cabecera tiene que traer además `kid`. Ver [Antes de buscar la clave](05-identidad-y-token.md#antes-de-buscar-la-clave).

## S

**`scp`.** Claim con los ámbitos que una persona concedió al token, separados por espacios. Un token de aplicación no la trae. Ver [La identidad que sale](05-identidad-y-token.md#la-identidad-que-sale).

**Sin sesión (stateless).** Modo del transporte MCP en el que el servidor no guarda nada entre peticiones: en cada `POST /mcp` se crean un servidor y un transporte nuevos y se cierran al terminar. `GET` y `DELETE` sobre `/mcp` responden 405, una vez pasados el token y el `Host`. Ver [Sin sesión](04-servidor-mcp-y-herramientas.md#sin-sesión-un-servidor-y-un-transporte-nuevos-por-petición) y el ADR [0002](adr/0002-mcp-sin-sesion.md).

**Streamable HTTP.** Transporte de MCP sobre HTTP: el cliente envía cada mensaje con un `POST` y el servidor responde en esa misma petición, con JSON o con un flujo de eventos; aquí, siempre con JSON (`enableJsonResponse`). Es el que usan el gestor y el cliente de Python. Ver [Sin sesión](04-servidor-mcp-y-herramientas.md#sin-sesión-un-servidor-y-un-transporte-nuevos-por-petición).

**`structuredContent`.** Campo del resultado de una herramienta MCP con la salida en JSON estructurado, validada con un esquema de zod; el resultado lleva además el mismo JSON como texto. En Python se llama `structured_content`. Ver [La salida](04-servidor-mcp-y-herramientas.md#la-salida-structuredcontent-y-el-mismo-json-como-texto).

## T

**Tenant.** La organización dentro de Entra ID a la que pertenecen las aplicaciones y las personas. El gestor solo acepta tokens de su tenant. Ver [Las claims, con las reglas de PyJWT](05-identidad-y-token.md#las-claims-con-las-reglas-de-pyjwt).

**`tid`.** Claim con el identificador del tenant que emitió el token. Tiene que ser igual a `ENTRA_TENANT_ID`. Ver [Las claims, con las reglas de PyJWT](05-identidad-y-token.md#las-claims-con-las-reglas-de-pyjwt).

**Token de acceso.** Token JWT firmado por Entra ID que se envía en la cabecera `Authorization: Bearer` y dice quién llama y para qué. El gestor valida el de cada petición antes de llegar a ninguna herramienta. Ver [Identidad: el token de Entra ID](05-identidad-y-token.md).

**Token de aplicación.** Token que una aplicación pide en nombre propio, sin persona (flujo de credenciales de cliente). No trae `scp` y sí `roles`. El agente usa uno, y en `/mcp` el gestor solo lo acepta si lo pidió la API (`azp`). Ver [Dos identidades, un solo validador](05-identidad-y-token.md#dos-identidades-un-solo-validador).

**Token delegado.** Token que actúa en nombre de una persona y trae `scp`. Es el que obtiene la API con On-Behalf-Of y el que exige `POST /bandeja`, con el ámbito `Documentos.Gestionar`. Ver [Dos identidades, un solo validador](05-identidad-y-token.md#dos-identidades-un-solo-validador).

## U

**`unpdf`.** Librería de JavaScript con la que se extrae el texto de los PDF. Sustituye a `pypdf` de Python; la paridad se comprueba con los 12 PDF de demostración. Ver [Extracción del texto con unpdf](06-bandeja-y-extraccion.md#extracción-del-texto-con-unpdf) y el ADR [0005](adr/0005-unpdf-con-paridad-comprobada.md).

## Z

**zod.** Librería de validación de datos de TypeScript. Define los esquemas de entrada y de salida de las herramientas MCP; hace el papel de pydantic en Python. Ver [Los argumentos, con zod](04-servidor-mcp-y-herramientas.md#los-argumentos-con-zod) y [Las mismas piezas, con otras librerías](11-equivalencias-con-python.md#las-mismas-piezas-con-otras-librerías).

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`src/identidad/validador.ts`](../src/identidad/validador.ts) | `ValidadorEntra`: RS256, JWKS, `aud`, `iss`, `tid`, `scp`, `roles` y `azp`. |
| [`src/mcp/llamante.ts`](../src/mcp/llamante.ts) | `Llamante`, el rol `Documentos.Leer` y el ámbito `Documentos.Gestionar`. |
| [`src/mcp/servidor-mcp.ts`](../src/mcp/servidor-mcp.ts) | Las herramientas MCP, `structuredContent` y `permiso_denegado`. |
| [`src/app.ts`](../src/app.ts) | El transporte sin sesión, los metadatos del recurso protegido y la protección contra DNS rebinding. |
| [`src/bandeja.ts`](../src/bandeja.ts) | La bandeja y la lectura del multipart. |
| [`src/db.ts`](../src/db.ts) y [`sql/gestor.sql`](../sql/gestor.sql) | El cerrojo consultivo, pgvector y el índice HNSW. |
| [`src/dominio/embeddings.ts`](../src/dominio/embeddings.ts) | Los embeddings y la identidad gestionada. |
| [`scripts/puerta.sh`](../scripts/puerta.sh) | La puerta. |

<!-- navegacion -->

---

[← 12. Decisiones, limitaciones y siguientes pasos](12-decisiones-y-limitaciones.md) · [Índice](README.md)
