# 6. La bandeja y la extracción del texto

Este apartado explica cómo entra un PDF en el gestor: el endpoint `POST /bandeja`, las comprobaciones que se hacen antes de guardar nada, cómo se saca el texto del PDF y de él los números de procedimiento y los NIF, y para qué sirven los embeddings. Está pensado para quien tenga que tocar la subida de documentos o entender por qué un PDF se rechaza. El token y el ámbito se explican en [5. Identidad](05-identidad-y-token.md); las herramientas que leen lo que aquí se guarda, en [4. El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md).

## Qué es la bandeja

La API de `expedientes-ia` sube aquí el PDF con el token de quien lo sube (el token OBO). El gestor lo valida, extrae el texto, guarda el documento con estado `bandeja` y devuelve su identificador. A partir de ahí, el agente lo lee por MCP con su token de aplicación y propone un expediente; archivarlo solo puede hacerlo una persona, con su token OBO ([4. El servidor MCP y las herramientas](04-servidor-mcp-y-herramientas.md)).

Dos reglas mandan en todo el endpoint (`src/bandeja.ts`):

- **El token se valida antes de leer el cuerpo.** Un cliente sin permiso no consigue que el servidor procese su archivo.
- **Los grupos que podrán ver el documento son los del token** de quien lo sube, nunca un dato de la petición. Un test sube un formulario con los campos `grupos_permitidos` y `subido_por` falsos y comprueba que se ignoran.

## El camino de un PDF

```mermaid
flowchart TD
    A["POST /bandeja<br/>multipart, campo archivo"] --> B{"Authorization: Bearer<br/>y token válido"}
    B -- "no" --> E401["401 detail"]
    B -- "sí" --> C{"Ámbito<br/>Documentos.Gestionar"}
    C -- "falta" --> E403["403 insufficient_scope"]
    C -- "sí" --> D{"Content-Length<br/>presente y numérico"}
    D -- "no" --> E411["411"]
    D -- "sí" --> F{"Content-Length mayor que<br/>10 MB + 64 KB"}
    F -- "sí" --> E422a["422 supera el máximo"]
    F -- "no" --> G["multer lee el multipart<br/>en memoria"]
    G -- "formulario no válido" --> E400["400"]
    G -- "archivo de más de 10 MB" --> E422a
    G --> H{"Campo archivo<br/>como fichero"}
    H -- "no" --> E422b["422 Falta el archivo"]
    H -- "sí" --> I["nombreSeguro"]
    I --> J{"Empieza por %PDF-<br/>y unpdf lo lee"}
    J -- "no" --> E422c["422 no es un PDF"]
    J -- "sí" --> K{"Hay texto"}
    K -- "no" --> E422d["422 sin texto"]
    K -- "sí" --> L["Extractores:<br/>procedimientos y NIF"]
    L --> M["INSERT en gestor.documentos<br/>estado bandeja"]
    M --> N["201 documento_id"]
```

## Respuestas del endpoint

El cuerpo de error es siempre `{"detail": "..."}`, como el de FastAPI en el gestor de Python.

| Estado | Cuándo | `detail` |
| --- | --- | --- |
| 201 | Documento guardado | (cuerpo `{"documento_id": "<uuid>"}`) |
| 400 | Multipart mal formado, más de un archivo o más de diez campos | `Formulario no válido` |
| 401 | Sin cabecera `Authorization`, con un esquema que no es `Bearer`, o con un token que no valida | `Falta el token de acceso` o `Token de acceso no válido` |
| 403 | Token sin el ámbito `Documentos.Gestionar` (también los tokens de aplicación, que no traen `scp`) | `Falta el ámbito Documentos.Gestionar` |
| 411 | Falta `Content-Length` o no es un número | `Falta la longitud de la petición` |
| 422 | Archivo de más de 10 MB | `El archivo supera el máximo de 10 MB` |
| 422 | No hay un campo `archivo` enviado como fichero | `Falta el archivo` |
| 422 | Los bytes no son un PDF legible | `El archivo no es un PDF` |
| 422 | El PDF no tiene capa de texto | `El PDF no tiene texto` |
| 500 | Cualquier otro fallo (por ejemplo, la base no responde) | `Internal Server Error`, sin más detalle |

> [!NOTE]
> No hay 413: el archivo demasiado grande da **422**, porque es lo que hace el gestor de Python y el cliente de `expedientes-ia` espera ese contrato. Lo fija el test `bandeja rechaza mas de 10 mb` de `src/bandeja.test.ts`.

Los 401 y 403 llevan cabecera `WWW-Authenticate`: `Bearer` si falta el token, `Bearer error="invalid_token"` si no vale y `Bearer error="insufficient_scope", scope="Documentos.Gestionar"` si falta el ámbito. Los mensajes de 422 están en la constante `MENSAJES_422`.

## Límites y validaciones, uno a uno

| Comprobación | Valor | Dónde |
| --- | --- | --- |
| Tamaño máximo del archivo | 10 MB (`TAMANO_MAXIMO = 10 * 1024 * 1024`) | `limits.fileSize` de multer |
| Corte previo por `Content-Length` | 10 MB más 64 KB (`MARGEN_MULTIPART`): lo que el multipart añade al archivo, con holgura | `leerPdf`, antes de leer el cuerpo |
| Archivos por petición | 1 (`files: 1`) | multer |
| Campos de texto por petición | 10 (`fields: 10`) | multer |
| Nombre del campo | `archivo` | `CAMPO_ARCHIVO` |
| Almacenamiento | En memoria (`multer.memoryStorage()`) | multer |
| Nombre del archivo en el formulario | Se lee como UTF-8 (`defParamCharset: "utf8"`) y llega entero (`preservePath: true`) | multer |

El corte por `Content-Length` existe para no guardar en memoria un archivo enorme: si la cabecera ya anuncia más de lo permitido, se responde 422 sin leer el cuerpo.

### El nombre del archivo

`nombreSeguro` deja solo un nombre, sin rutas ni caracteres de control, igual que `_nombre_seguro` de Python:

1. Cambia `\` por `/` y parte la ruta.
2. Descarta los componentes vacíos y los `.`, y se queda con el último.
3. Quita lo que `str.isprintable()` de Python no da por imprimible (categorías Unicode C, Zl, Zp y Zs, salvo el espacio normal) y los espacios de los lados.
4. Corta a 255 caracteres (caracteres, no bytes).
5. Si queda vacío, usa `documento.pdf`.

```ts
const NO_IMPRIMIBLE = /[\p{C}\p{Zl}\p{Zp}]|(?! )\p{Zs}/gu;
```

Así, `../../demanda-nordelia.pdf` se guarda como `demanda-nordelia.pdf` y `carpeta/demanda-ñ/` como `demanda-ñ`.

## Extracción del texto con unpdf

`extraerTexto` (`src/dominio/texto.ts`) hace tres cosas:

1. **Comprueba la cabecera.** Si los bytes no empiezan por `%PDF-`, lanza `no_es_pdf` sin intentar abrirlo.
2. **Lee el PDF con `unpdf`** (`getDocumentProxy` y `extractText` con `mergePages: false`). Se le pasa una copia del búfer, porque `unpdf` se queda con el que recibe. Cualquier fallo al leerlo se trata como `no_es_pdf`: el PDF viene de fuera.
3. **Une las páginas** con un salto de línea, quita los caracteres nulos (Postgres no los admite en columnas de texto) y recorta. Si no queda nada, lanza `sin_texto`: es el caso de un escaneo sin capa de texto.

En `src/bandeja.ts`, la función `extraer` traduce esos dos mensajes a los 422 de la tabla; cualquier otro error de la extracción se responde como `no_es_pdf`.

## Los extractores de procedimientos y NIF

Al guardar, el gestor saca del texto los números de procedimiento y los NIF y los guarda en columnas propias. Es una copia suya: no depende de lo que diga después quien llame. El código está en `src/dominio/extractores.ts` y porta `agente/extractores.py` de `expedientes-ia`.

```ts
// `\b` de JS es ASCII y el de Python es Unicode: se imita con lookarounds sobre letras, números y «_».
const INICIO = String.raw`(?<![\p{L}\p{N}_])`;
const FIN = String.raw`(?![\p{L}\p{N}_])`;
const RE_PROCEDIMIENTO = new RegExp(`${INICIO}\\d{1,5}/\\d{4}${FIN}`, "gu");
const RE_NIF_CON_GUIONES = new RegExp(
  `${INICIO}(?:\\d{8}-?[A-Z]|[ABCDEFGHJNPQRSUVW]-?\\d{7}-?[0-9A-J])${FIN}`,
  "giu",
);
```

| Función | Qué busca | Resultado |
| --- | --- | --- |
| `extraerNumerosProcedimiento` | De uno a cinco dígitos, una barra y cuatro dígitos (`214/2026`) | Sin duplicados y en orden de aparición |
| `extraerNifs` | Ocho dígitos y una letra (con guion opcional), o una letra de sociedad, siete dígitos y un dígito o letra de control | En mayúsculas, sin guiones y sin duplicados |

El motivo de los `lookarounds` es que `\b` en JavaScript solo conoce ASCII y en Python conoce Unicode. Con `\b` de JS, `n.º214/2026` o `ñB12345674` darían coincidencias que Python no da. Los tests de `src/dominio/extractores.test.ts` fijan esos casos (`n.º214/2026` no coincide; `n.º 214/2026` sí).

> [!NOTE]
> Las expresiones comprueban la forma, no la letra o el dígito de control del NIF.

## Embeddings: para qué se usan

Los embeddings (`src/dominio/embeddings.ts`) se calculan **solo para la consulta** de la herramienta `buscar_expedientes`: se embebe el texto que manda el agente y se compara con el embedding del resumen de cada expediente (columna `resumen_embedding`, ver [7. Datos y persistencia](07-datos-y-persistencia.md#la-búsqueda-de-expedientes)). El gestor no calcula embeddings de los documentos que llegan a la bandeja. Los de los expedientes no se calculan en este servicio: `insertarExpediente` recibe el vector ya calculado.

La dimensión es siempre 768 (`DIMENSION`): si un proveedor devuelve otra, la función falla con un error, en lugar de guardar o comparar un vector que no cuadra.

```mermaid
flowchart LR
    Q["Consulta de<br/>buscar_expedientes"] --> P{"PROVEEDOR_IA"}
    P -- "ollama" --> O["POST OLLAMA_URL/api/embed<br/>prefijo search_query"]
    P -- "azure" --> Z["POST Azure OpenAI<br/>token de Entra, sin clave"]
    O --> V["Vector de 768 posiciones"]
    Z --> V
    V --> R["Búsqueda por similitud<br/>en gestor.expedientes"]
```

| | Ollama (`PROVEEDOR_IA=ollama`, por defecto) | Azure OpenAI (`PROVEEDOR_IA=azure`) |
| --- | --- | --- |
| Petición | `POST {OLLAMA_URL}/api/embed` con `model` (`MODELO_EMBEDDINGS`, por defecto `nomic-embed-text`) e `input` | `POST {endpoint}/openai/deployments/{despliegue}/embeddings?api-version=...` con `input` y `dimensions: 768` |
| Prefijo | `search_query: ` delante de la consulta, propio de nomic | Ninguno: el prefijo es de nomic |
| Autenticación | Ninguna | `Authorization: Bearer` con un token de Entra para `https://cognitiveservices.azure.com/.default` |
| Credencial | | `ManagedIdentityCredential` si hay `AZURE_CLIENT_ID_IDENTIDAD`; si no, `DefaultAzureCredential` |
| Falta de configuración | | `crearEmbebedor` falla al crearse sin `AZURE_OPENAI_ENDPOINT` o sin `AZURE_OPENAI_DESPLIEGUE_EMBEDDINGS` |
| Tiempo máximo | 30 s (`TIMEOUT_MS`) | 30 s |

En ambos casos, una respuesta que no es 2xx lanza `El proveedor de embeddings ha respondido <estado>`, y una respuesta sin vector, un error propio de cada proveedor.

> [!IMPORTANT]
> Con Azure no hay claves: el gestor se niega a arrancar si encuentra `AZURE_OPENAI_API_KEY` o `AZURE_OPENAI_AD_TOKEN` en el entorno (`comprobarConfigAzure`). Más en [9. Desarrollo en local](09-desarrollo-local.md#problemas-frecuentes) y en [8. Seguridad](08-seguridad.md).

El embebedor se crea al construir la app (`crearApp`), pero no se llama hasta que alguien usa `buscar_expedientes`: subir un PDF a la bandeja no necesita Ollama ni Azure.

## La paridad con pypdf

El gestor de Python extrae el texto con `pypdf`; este usa `unpdf`. Para que el cambio de librería no altere lo que el agente ve, hay una comprobación de paridad ([ADR 0005](adr/0005-unpdf-con-paridad-comprobada.md)):

- `pruebas/pdf/` tiene los 12 PDF de demostración, copia de `backend/datos/pdf/` de `expedientes-ia`.
- `pruebas/paridad-pdf.json` es una fotografía de lo que extrae Python de cada uno: por PDF, `numeros_procedimiento`, `nifs` y `texto`.
- `src/dominio/texto.test.ts` comprueba, para cada PDF, que los números de procedimiento y los NIF son idénticos a los de Python y que el texto coincide **salvo espacios en blanco** (se compactan los espacios y los saltos antes de comparar). En un test aparte comprueba que la lista de PDF y la del JSON son las mismas (12). Además comprueba que algo que no empieza por `%PDF-` y un PDF corrupto dan `no_es_pdf`.

Los espacios y los saltos de línea pueden variar entre las dos librerías, por eso la comparación del texto los normaliza.

### Cómo se regenera

Si cambian los PDF o el extractor de Python, se vuelven a copiar los PDF y se regenera el JSON desde `expedientes-ia`, con el entorno de su backend:

```bash
cd ../expedientes-ia/backend
uv run python pruebas_interop/generar_paridad.py
```

El script escribe en `pruebas/paridad-pdf.json` de este repositorio, que busca en la carpeta hermana `expedientes-gestor-ts` (o en la ruta que se le pase como argumento). Para esto, `expedientes-ia` tiene que estar clonado en la carpeta hermana. El contrato completo del gestor de Python está en [su apartado 7](https://github.com/pedroleni/expedientes-ia/blob/main/docs/07-gestor-documental-y-mcp.md) y la comparación con este, en [11. Equivalencias con Python](11-equivalencias-con-python.md).

## Dónde está en el código

| Fichero | Qué contiene |
| --- | --- |
| [`src/bandeja.ts`](../src/bandeja.ts) | `manejadorBandeja`, la validación del token y el ámbito, los límites de multer, `nombreSeguro` y los mensajes de 422 |
| [`src/bandeja.test.ts`](../src/bandeja.test.ts) | Los tests de `POST /bandeja`: 201, 400, 401, 403, 411, 422, 500 y `nombreSeguro` |
| [`src/dominio/texto.ts`](../src/dominio/texto.ts) | `extraerTexto` con `unpdf` |
| [`src/dominio/texto.test.ts`](../src/dominio/texto.test.ts) | La paridad con pypdf sobre los 12 PDF de demostración |
| [`src/dominio/extractores.ts`](../src/dominio/extractores.ts) | Los extractores de números de procedimiento y NIF |
| [`src/dominio/embeddings.ts`](../src/dominio/embeddings.ts) | `crearEmbebedor`: Ollama, o Azure OpenAI con un token de Entra ID (la identidad gestionada de `AZURE_CLIENT_ID_IDENTIDAD` o `DefaultAzureCredential`) |
| [`pruebas/paridad-pdf.json`](../pruebas/paridad-pdf.json) | Lo que extrae Python de los 12 PDF |
| [`pruebas/pdf/`](../pruebas/pdf) | Los 12 PDF de demostración |
| [`src/dominio/repositorio.ts`](../src/dominio/repositorio.ts) | `guardarDocumento`, que extrae procedimientos y NIF al guardar |

<!-- navegacion -->

---

[← 5. Identidad: el token de Entra ID](05-identidad-y-token.md) · [Índice](README.md) · [7. Datos y persistencia →](07-datos-y-persistencia.md)
