#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# server/db.ts と同じローカル既定値。環境変数があればそちらを優先する。
export DATABASE_URL="${DATABASE_URL:-postgres://orderlab:orderlab@localhost:55433/orderlab?sslmode=disable}"

exec pnpm exec dbmate "$@"
