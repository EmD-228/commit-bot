#!/usr/bin/env bash
# Tests simulés partie 2 : scripts avec curl mocké + repo git local.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); echo "PASS: $1"; }
bad()  { FAIL=$((FAIL+1)); echo "FAIL: $1"; }

TMP=$(mktemp -d)
# common.sh charge .env depuis la racine du repo : .env vide temporaire.
trap 'rm -rf "$TMP"; rm -f "$ROOT/.env" "$ROOT/.bot_state" "$ROOT/.cosmetic_state"' EXIT
: > "$ROOT/.env"
MOCK="$TMP/bin"; mkdir -p "$MOCK"
cat > "$MOCK/curl" <<'EOF'
#!/usr/bin/env bash
echo '{"data":{"user":{"contributionsCollection":{"contributionCalendar":{"totalContributions":3},"totalPullRequestContributions":0}}}}'
EOF
chmod +x "$MOCK/curl"
TARGET="$TMP/target.git"; WORK="$TMP/work"
git init --quiet --bare "$TARGET"
git clone --quiet "$TARGET" "$WORK"
(cd "$WORK" && echo "# target" > README.md && git add . && git -c user.email=t@t -c user.name=t commit --quiet -m init && git push --quiet origin HEAD)

run_bot() {
    ( env -i PATH="$MOCK:$PATH" HOME="$TMP" \
        BOT_MODE="$1" GITHUB_PRO_USER="$2" GITHUB_PRO_TOKEN="$3" \
        GITHUB_PERSO_USER=perso GITHUB_PERSO_EMAIL=perso@t.t GITHUB_PERSO_REPO=target \
        GITHUB_PERSO_TOKEN=fake TARGET_CLONE_DIR="$WORK" TARGET_LOG_FILE=notes.md \
        TARGET_PUSH_URL="$TARGET" MIN_COMMITS_PER_DAY="$4" MAX_COMMITS_PER_DAY=10 \
        bash "$ROOT/bot.sh" 2>&1 )
}
out=$(run_bot standalone '' '' 2)
[[ "$out" == *"Mode : standalone"* ]] && ok "bot.sh standalone: log Mode" || bad "bot.sh standalone: log Mode ($out)"
[[ "$out" == *"objectif du jour = 2"* ]] && ok "bot.sh standalone: objectif MIN" || bad "bot.sh standalone: objectif ($out)"
[[ "$out" == *"Terminé : 2 commit(s)"* ]] && ok "bot.sh standalone: 2 commits poussés" || bad "bot.sh standalone: push ($out)"
n=$(git -C "$WORK" log --oneline --author="perso@t.t" | wc -l)
[ "$n" -ge 2 ] && ok "bot.sh standalone: commits dans le clone ($n)" || bad "bot.sh standalone: commits ($n)"

out=$(run_bot sync pro tok 1)
[[ "$out" == *"Contributions pro aujourd'hui : 3"* ]] && ok "bot.sh sync: lit le pro (mock)" || bad "bot.sh sync: lecture pro ($out)"
[[ "$out" == *"Mode : sync"* ]] && ok "bot.sh sync: log Mode" || bad "bot.sh sync: log Mode ($out)"

out=$( ( env -i PATH="$PATH" HOME="$TMP" BOT_MODE=standalone \
    GITHUB_PERSO_USER=perso GITHUB_PERSO_EMAIL=perso@t.t GITHUB_PERSO_REPO=target GITHUB_PERSO_TOKEN=fake \
    bash "$ROOT/backfill.sh" --from 2026-01-01 --to 2026-01-02 ) 2>&1 )
[[ "$out" == *"nécessite le mode sync"* ]] && ok "backfill.sh standalone: refus explicite" || bad "backfill.sh standalone: refus ($out)"

out=$( ( rm -f "$ROOT/.bot_state"; env -i PATH="$MOCK:$PATH" HOME="$TMP" BOT_MODE=standalone \
    GITHUB_PERSO_USER=perso GITHUB_PERSO_EMAIL=perso@t.t GITHUB_PERSO_REPO=target GITHUB_PERSO_TOKEN=fake \
    TARGET_CLONE_DIR="$WORK" TARGET_LOG_FILE=notes.md TARGET_PUSH_URL="$TARGET" \
    MIN_COMMITS_PER_DAY=1 MAX_COMMITS_PER_DAY=10 LOOKBACK_DAYS=2 \
    bash "$ROOT/catchup.sh" ) 2>&1 )
[[ "$out" == *"Mode : standalone"* ]] && ok "catchup.sh standalone: log Mode" || bad "catchup.sh standalone: log Mode ($out)"
[[ "$out" == *"Terminé"* || "$out" == *"à jour"* ]] && ok "catchup.sh standalone: exécution propre" || bad "catchup.sh standalone: exécution ($out)"

out=$( ( rm -f "$ROOT/.cosmetic_state"; env -i PATH="$MOCK:$PATH" HOME="$TMP" BOT_MODE=standalone \
    GITHUB_PERSO_USER=perso GITHUB_PERSO_EMAIL=perso@t.t GITHUB_PERSO_REPO=target GITHUB_PERSO_TOKEN=fake \
    TARGET_CLONE_DIR="$WORK" TARGET_LOG_FILE=notes.md TARGET_PUSH_URL="$TARGET" \
    bash "$ROOT/cosmetic.sh" ) 2>&1 )
[[ "$out" == *"aucune PR falsifiée"* ]] && ok "cosmetic.sh standalone: 0 PR" || bad "cosmetic.sh standalone: 0 PR ($out)"

cat > "$MOCK/curl" <<'EOF'
#!/usr/bin/env bash
echo '{"data":{"user":{"contributionsCollection":{"contributionCalendar":{"totalContributions":5,"weeks":[{"contributionDays":[{"date":"2026-12-01","contributionCount":5}]}]}}}}}'
EOF
out=$( ( env -i PATH="$MOCK:$PATH" HOME="$TMP" BOT_MODE=standalone \
    GITHUB_PERSO_USER=perso GITHUB_PERSO_TOKEN=fake \
    bash "$ROOT/weekly-summary.sh" ) 2>&1 )
[[ "$out" == *"section compte pro omise"* ]] && ok "weekly-summary standalone: section pro omise" || bad "weekly-summary standalone ($out)"
[[ "$out" != *"Compte pro — total"* ]] && ok "weekly-summary standalone: pas de champ pro" || bad "weekly-summary standalone: champ pro présent"

echo "PARTIE2: $PASS OK, $FAIL KO"
[ "$FAIL" -eq 0 ]