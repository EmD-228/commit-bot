#!/usr/bin/env bash
# Tests simulés de commit-bot (aucun appel réseau réel : curl est mocké).
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "PASS: $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL: $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (attendu=$2, obtenu=$3)"; fi }

# --- Syntaxe ---
for f in *.sh lib/*.sh; do
    if bash -n "$f" 2>/dev/null; then ok "bash -n $f"; else bad "bash -n $f"; fi
done

# --- Duplication : un seul bloc de logs Mode/Fenêtre dans weekly-summary.sh ---
n=$(grep -c 'log "Mode : \$BOT_MODE"' weekly-summary.sh)
check "weekly-summary: 1 seul log Mode" 1 "$n"
n=$(grep -c 'resolve_bot_mode' weekly-summary.sh)
check "weekly-summary: 1 seul resolve_bot_mode" 1 "$n"

# --- resolve_bot_mode : 9 scénarios ---
# common.sh fait cd vers PROJECT_DIR et charge .env depuis là : on crée donc
# un .env vide à la racine du repo, supprimé à la fin des tests.
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"; rm -f "$ROOT/.env"' EXIT
: > "$ROOT/.env"
cat > "$TMP/t.sh" <<'EOF'
set -euo pipefail
BOT_TAG="t"; BOT_LABEL="T"
source "$PROJECT_LIB"
load_env
resolve_bot_mode
echo "MODE=$BOT_MODE"
EOF
run_mode() {
    ( PROJECT_LIB="$ROOT/lib/common.sh" \
      env -i PATH="$PATH" HOME="$HOME" PROJECT_LIB="$ROOT/lib/common.sh" \
        BOT_MODE="$1" GITHUB_PRO_USER="$2" GITHUB_PRO_TOKEN="$3" \
        bash "$TMP/t.sh" 2>&1 | tail -1 )
}
check "1. auto sans pro -> standalone"  "MODE=standalone" "$(run_mode auto '' '')"
check "2. auto avec pro -> sync"        "MODE=sync"       "$(run_mode auto user tok)"
check "3. absent sans pro -> standalone" "MODE=standalone" "$(run_mode '' '' '')"
check "4. absent avec pro -> sync"      "MODE=sync"       "$(run_mode '' user tok)"
check "5. sync avec pro -> sync"        "MODE=sync"       "$(run_mode sync user tok)"
check "6. standalone sans pro -> standalone" "MODE=standalone" "$(run_mode standalone '' '')"
out=$(run_mode sync '' ''); [[ "$out" == "MODE=sync" ]] && ok "7. sync sans pro -> sync (validation pro via require_pro_vars_if_sync)" || bad "7. sync sans pro ($out)"
out=$(run_mode standalone user tok); [[ "$out" == "MODE=standalone" ]] && ok "8. standalone ignore le pro" || bad "8. standalone ignore le pro ($out)"
out=$(run_mode bogus '' ''); [[ "$out" == *"BOT_MODE invalide"* ]] && ok "9. mode invalide -> erreur" || bad "9. mode invalide ($out)"

echo "PARTIE1: $PASS OK, $FAIL KO"
[ "$FAIL" -eq 0 ]