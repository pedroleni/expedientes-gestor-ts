# 0005. unpdf, con la paridad con pypdf comprobada

## Estado

Aceptada.

## Contexto

`POST /bandeja` extrae el texto del PDF y de él salen los números de procedimiento y los NIF con los que se buscan expedientes
candidatos. El gestor de Python lo hace con `pypdf`. Si el mismo PDF diera números o NIF distintos según el gestor, los
candidatos cambiarían. `pypdf` no existe en Node, y `unpdf` y `pypdf` no son el mismo extractor.

## Decisión

- **`unpdf`** extrae el texto (`extraerTexto`, en `src/dominio/texto.ts`): `getDocumentProxy` y `extractText` con
  `mergePages: false`; une las páginas con un salto de línea, quita el carácter nulo (Postgres no lo admite) y distingue dos
  errores, `no_es_pdf` (no empieza por `%PDF-` o no se puede leer) y `sin_texto`.
- **La paridad se comprueba, no se supone.** `pruebas/paridad-pdf.json` lo genera Python (con `pypdf`, desde
  `backend/pruebas_interop/generar_paridad.py` de `expedientes-ia`) a partir de los 12 PDF de demostración de
  `backend/datos/pdf/` de ese repositorio; `pruebas/pdf/` es una copia de esos mismos ficheros. Para cada uno guarda los números
  de procedimiento, los NIF y el texto.
- **`src/dominio/texto.test.ts` compara** el resultado de `extraerTexto` con ese fichero: los **números de procedimiento y los
  NIF tienen que ser exactamente iguales** y el **texto, igual salvo espacios** (se compactan los blancos con `\s+` antes de
  comparar). Otra prueba comprueba que el fichero cubre exactamente los 12 PDF de la carpeta.

## Consecuencias

Positivas:

- Un cambio de `unpdf` que altere lo que se extrae de alguno de los 12 PDF (más allá de los espacios) hace fallar un test.
- Todo en Node: sin proceso de Python ni servicio aparte para leer un PDF.
- Los extractores de números y NIF, que son lo que decide, dan lo mismo en los dos gestores para los PDF de demostración.

Negativas y costes aceptados:

- La paridad vale para los 12 PDF de demostración, **no para cualquier documento**: otro PDF podría dar un texto algo distinto.
- `paridad-pdf.json` es una fotografía de Python: hay que regenerarlo a mano si cambian los PDF o el extractor.
- El texto puede diferir en espacios; los extractores no dependen de ellos, pero el texto que lee el agente sí puede variar.
- Un PDF escaneado, sin capa de texto, se rechaza con `sin_texto`: no hay OCR.
- `unpdf` usa su propia compilación de PDF.js, que analiza el PDF en el bucle de eventos (sin worker), y `extraerTexto` no tiene
  plazo. En Python, `pypdf` corre en un hilo aparte con `asyncio.to_thread`. Ver las
  [limitaciones](../12-decisiones-y-limitaciones.md#limitaciones-conocidas).

## Alternativas consideradas

- **`pdf-parse`.** También se apoya en PDF.js; `unpdf` ya da lo que hace falta aquí (el texto separado por páginas con
  `mergePages: false`), así que no aportaría nada para este uso.
- **`pdfjs-dist` directamente.** `unpdf` lleva dentro su propia compilación de PDF.js (`pdfjs-dist` es solo una dependencia
  opcional suya); usar PDF.js a mano obligaría a resolver la carga en Node y la extracción página a página que `unpdf` ya
  resuelve.
- **Llamar a Python para extraer el texto.** Garantizaría el mismo resultado, pero obligaría a desplegar y mantener un
  servicio de Python junto a un gestor cuyo objetivo es no depender de él.
- **No comprobar la paridad.** Los candidatos podrían cambiar de un gestor a otro sin que nadie se enterase.

## Esquema

```mermaid
flowchart LR
    pdf["12 PDF de demostración<br/>backend/datos/pdf de expedientes-ia"] --> py["Python con pypdf<br/>generar_paridad.py"]
    py --> json["pruebas/paridad-pdf.json"]
    pdf -->|"copia"| copia["pruebas/pdf"]
    copia --> ts["extraerTexto<br/>unpdf"]
    ts --> test{"texto.test.ts"}
    json --> test
    test -->|"números y NIF"| ig["Exactamente iguales"]
    test -->|"texto"| sp["Iguales salvo espacios"]
```

[Volver a las decisiones](../12-decisiones-y-limitaciones.md)
