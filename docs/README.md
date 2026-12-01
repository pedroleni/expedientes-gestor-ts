# Documentación de expedientes-gestor-ts

`expedientes-gestor-ts` es el gestor documental de
[`expedientes-ia`](https://github.com/pedroleni/expedientes-ia), escrito en Node y TypeScript. Es el «otro
sistema» al que llaman la API y el agente: recibe los PDF en una bandeja, los guarda con su texto en
Postgres, donde también están los expedientes, y expone un servidor MCP con cuatro herramientas. Los permisos los decide aquí, a partir del
token de Entra ID de quien llama, y nunca el agente.

Es una segunda implementación del gestor de Python, con el mismo contrato: puede sustituirlo sin cambiar
una línea de la API, del agente ni de la web. Esta carpeta explica cómo está hecho, por qué y cómo se
arranca y se prueba.

## Resumen en un minuto

```mermaid
flowchart LR
    agente(["Agente<br/>token de aplicación"]) -->|"leer, buscar, describir<br/>por MCP"| mcp["/mcp<br/>servidor MCP sin sesión"]
    api(["API<br/>token OBO de la persona"]) -->|"archivar por MCP"| mcp
    api -->|"sube el PDF"| bandeja["POST /bandeja"]
    mcp --> token{"¿Token válido<br/>y con permiso?"}
    bandeja --> token
    token -->|"no"| error["401, 403 o<br/>permiso_denegado"]
    token -->|"sí"| repo["Repositorio SQL"]
    repo --> pg[("Postgres<br/>esquema gestor<br/>pgvector")]
```

- **La frontera de confianza está aquí.** El gestor valida cada token y decide con sus propios datos qué
  puede hacer quien llama. El agente solo puede leer; archivar exige el token de una persona y se limita a
  los expedientes de su equipo.
- **El mismo contrato que el gestor de Python**, que es la fuente de verdad. Si algo no cuadra con su
  cliente, se corrige este servidor.
- **Sin sesión**: un servidor MCP y un transporte nuevos en cada petición.
- **El PDF da el mismo resultado que en Python**: una prueba compara lo que extrae `unpdf` con lo que
  extrae `pypdf` en los 12 documentos de demostración.
- **Probado contra el cliente real del agente**, además de con sus propios tests contra un Postgres de
  verdad.

## Índice

| # | Apartado | De qué trata |
| --- | --- | --- |
| 1 | [Visión general](01-vision-general.md) | Qué es, el contrato, qué hace y qué no, cuándo se usa y el stack. |
| 2 | [Arquitectura](02-arquitectura.md) | Los módulos y cómo dependen entre sí, quién llama y con qué identidad, dónde se ejecuta y la estructura del repositorio. |
| 3 | [Funcionamiento paso a paso](03-funcionamiento-paso-a-paso.md) | El arranque, una subida, una lectura del agente, un archivado y qué responde cuando algo falla. |
| 4 | [El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md) | El transporte sin sesión, las cuatro herramientas, el `Llamante`, la matriz de permisos y los errores sin datos. |
| 5 | [Identidad: el token de Entra ID](05-identidad-y-token.md) | La validación con `jose`, las reglas de las claims, los tokens de aplicación y OBO, y qué se rechaza. |
| 6 | [La bandeja y la extracción del texto](06-bandeja-y-extraccion.md) | `POST /bandeja`, la extracción con `unpdf`, los números y NIF, los embeddings y la paridad con Python. |
| 7 | [Datos y persistencia](07-datos-y-persistencia.md) | El esquema `gestor`, el repositorio SQL, el cerrojo de arranque y la base de test. |
| 8 | [Seguridad](08-seguridad.md) | El modelo de amenazas y cada capa de defensa, con su sitio en el código y el test que la prueba. |
| 9 | [Desarrollo en local](09-desarrollo-local.md) | Requisitos, las tres formas de arrancarlo, las variables de entorno y los problemas frecuentes. |
| 10 | [Calidad, tests y CI](10-calidad-tests-y-ci.md) | Los tests, la puerta, la CI, la paridad del PDF y la prueba con el cliente de Python. |
| 11 | [Equivalencias con el gestor de Python](11-equivalencias-con-python.md) | Fichero a fichero y librería a librería, las diferencias que quedan y cómo se cambia el contrato. |
| 12 | [Decisiones, limitaciones y siguientes pasos](12-decisiones-y-limitaciones.md) | Los ADR resumidos, las decisiones menores, lo que falta y la hoja de ruta. |
| 13 | [Glosario](13-glosario.md) | Los términos de identidad, MCP y datos que usa la documentación. |

## Por dónde empezar

```mermaid
flowchart LR
    inicio{"¿Qué buscas?"}
    inicio -->|"entender qué es<br/>en diez minutos"| r1["1 Visión general<br/>2 Arquitectura<br/>3 Funcionamiento"]
    inicio -->|"revisar la seguridad"| r2["4 Servidor MCP<br/>5 Identidad<br/>8 Seguridad"]
    inicio -->|"arrancarlo o probarlo"| r3["9 Desarrollo en local<br/>10 Calidad y CI"]
    inicio -->|"cambiar el código"| r4["6 Bandeja<br/>7 Datos<br/>11 Equivalencias"]
    inicio -->|"saber por qué está así"| r5["12 Decisiones<br/>adr/"]
```

## Otros documentos

| Documento | Qué contiene |
| --- | --- |
| [`README.md`](../README.md) | La presentación del repositorio y el arranque rápido. |
| [`docs/adr/`](adr/) | Los cinco registros de decisiones de arquitectura. |
| [`docs/clean-code.md`](clean-code.md) | Las normas de código que se aplican a este repositorio. |
| [Documentación de `expedientes-ia`](https://github.com/pedroleni/expedientes-ia/blob/main/docs/README.md) | El sistema completo: el agente, la API, la web, la identidad y el despliegue. Su apartado 7 describe el contrato del gestor de Python, y el 17, esta implementación vista desde allí. |

> [!NOTE]
> Los diagramas están hechos con [Mermaid](https://mermaid.js.org/), que GitHub dibuja directamente.
> En otros visores de Markdown puede hacer falta una extensión para verlos.
