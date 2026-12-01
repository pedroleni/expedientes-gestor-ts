/**
 * Crea la base de test del gestor si no existe (por defecto, `expedientes_test_ts`). Se conecta a la
 * base `postgres` del mismo servidor de `DATABASE_URL_TEST`. Solo crea bases cuyo nombre contiene
 * «test» y está hecho de letras minúsculas, cifras y guiones bajos, porque el nombre va dentro del SQL.
 * Nunca borra nada.
 *
 * Uso: `npx tsx pruebas/crear-base-test.ts` (lo llama `scripts/puerta.sh`).
 */

import pg from "pg";
import { comprobarBaseDeTest } from "../src/base-de-test.js";
import { URL_TEST } from "./apoyo-db.js";

const NOMBRE_VALIDO = /^[a-z0-9_]+$/;

async function crearBaseTest(url: string): Promise<void> {
  comprobarBaseDeTest(url);
  const destino = new URL(url);
  const base = destino.pathname.slice(1);
  if (!NOMBRE_VALIDO.test(base)) throw new Error("El nombre de la base de test solo admite [a-z0-9_]");
  destino.pathname = "/postgres";
  const cliente = new pg.Client({ connectionString: destino.toString() });
  await cliente.connect();
  try {
    const { rowCount } = await cliente.query("SELECT 1 FROM pg_database WHERE datname = $1", [base]);
    if (rowCount === 0) {
      await cliente.query(`CREATE DATABASE ${base}`);
      console.log(`Base ${base} creada.`);
    }
  } finally {
    await cliente.end();
  }
}

try {
  await crearBaseTest(URL_TEST);
} catch (error) {
  // Sin la URL: lleva la contraseña.
  console.error("No se ha podido crear la base de test:", error instanceof Error ? error.message : error);
  process.exit(1);
}
