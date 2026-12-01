#!/usr/bin/env bash
# Puerta de calidad del gestor: tipos, lint, tests y build. Lo mismo que la CI.
# Uso: bash scripts/puerta.sh   (o npm run puerta). Necesita un Postgres con pgvector en
# DATABASE_URL_TEST (por defecto, expedientes_test_ts en localhost:5433, el de expedientes-ia).
set -euo pipefail

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DATABASE_URL_TEST="${DATABASE_URL_TEST:-postgresql://expedientes:expedientes@localhost:5433/expedientes_test_ts}"
fallos=()
resumen=()

paso() {
  local nombre="$1"
  shift
  echo
  echo "==> ${nombre}"
  if (cd "${RAIZ}" && "$@"); then
    resumen+=("OK     ${nombre}")
  else
    resumen+=("FALLA  ${nombre}")
    fallos+=("${nombre}")
  fi
}

cd "${RAIZ}"
test -d node_modules || npm ci
npx tsx pruebas/crear-base-test.ts || echo "Aviso: no se pudo crear la base de test; vitest puede fallar."

paso "tsc --noEmit" npm run typecheck
paso "eslint" npm run lint
paso "vitest" npx vitest run
paso "build" npm run build

echo
echo "==== Resumen de la puerta ===="
printf '%s\n' "${resumen[@]}"

if ((${#fallos[@]} > 0)); then
  echo "Puerta en rojo (${#fallos[@]} paso(s) fallan)."
  exit 1
fi
echo "Puerta en verde."
