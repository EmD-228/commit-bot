#!/usr/bin/env bash
#
# Weekly Summary
#
# Une fois par semaine, poste un récap Discord :
#   - Activité du compte pro (jours actifs, total contribs)
#   - Activité du compte perso (graphe rempli)
#
# Cron suggéré (dimanche 22h) :
#   0 22 * * 0 /bin/bash /<chemin-absolu>/commit-bot/weekly-summary.sh >> bot.log 2>&1
#

set -euo pipefail

BOT_TAG="weekly"
BOT_LABEL="Weekly Summary"
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

require_commands curl jq
load_env
require_vars GITHUB_PRO_USER GITHUB_PRO_TOKEN GITHUB_PERSO_USER GITHUB_PERSO_TOKEN
[ -n "${DISCORD_WEBHOOK_URL:-}" ] || log "DISCORD_WEBHOOK_URL absent : le résumé ne sera pas envoyé"

# --- Fenêtre temporelle : 7 derniers jours ---
FROM_DATE=$(date_days_ago 6 "%Y-%m-%d")
TO_DATE=$(date +"%Y-%m-%d")
FROM="${FROM_DATE}T00:00:00${TZ_OFFSET}"
TO="${TO_DATE}T23:59:59${TZ_OFFSET}"

log "Fenêtre : $FROM_DATE → $TO_DATE"

CALENDAR_FIELDS="contributionCalendar{totalContributions weeks{contributionDays{date contributionCount}}}"

# --- Pro ---
# Compte pro indisponible (désactivé, token expiré...) : on omets la section
# pro du récap au lieu de faire échouer le run.
pro_available=true
if ! pro_resp=$(query_contributions "$GITHUB_PRO_USER" "$GITHUB_PRO_TOKEN" "$FROM" "$TO" "$CALENDAR_FIELDS" 2>&1); then
    pro_available=false
    log "Compte pro indisponible — section pro omise du récap"
    log "  (${pro_resp#[$BOT_TAG] ERREUR : })"
fi

pro_total=""; pro_active_days=""; pro_best=""
if $pro_available; then
    pro_total=$(echo "$pro_resp" | jq -r '.data.user.contributionsCollection.contributionCalendar.totalContributions // 0')
    pro_active_days=$(echo "$pro_resp" | jq '[.data.user.contributionsCollection.contributionCalendar.weeks[].contributionDays[] | select(.contributionCount > 0)] | length')
    pro_best=$(echo "$pro_resp" | jq -r '[.data.user.contributionsCollection.contributionCalendar.weeks[].contributionDays[]] | sort_by(.contributionCount) | reverse | .[0] | "\(.date) (\(.contributionCount))"')

    log "Pro : $pro_total contribs sur $pro_active_days jours actifs"
fi

# --- Perso ---
perso_resp=$(query_contributions "$GITHUB_PERSO_USER" "$GITHUB_PERSO_TOKEN" "$FROM" "$TO" "$CALENDAR_FIELDS")
perso_total=$(echo "$perso_resp" | jq -r '.data.user.contributionsCollection.contributionCalendar.totalContributions // 0')
perso_active_days=$(echo "$perso_resp" | jq '[.data.user.contributionsCollection.contributionCalendar.weeks[].contributionDays[] | select(.contributionCount > 0)] | length')

log "Perso : $perso_total contribs sur $perso_active_days jours actifs"

# --- Build Discord embed ---
# Si le compte pro est indisponible, on ne montre pas de champs pro vides :
# on affiche explicitement le mode autonome.
if $pro_available; then
    pro_fields=$(jq -nc \
        --arg pro_total "$pro_total" \
        --arg pro_days "$pro_active_days" \
        --arg pro_best "$pro_best" \
        '[
          {name:"Compte pro — total", value:$pro_total, inline:true},
          {name:"Compte pro — jours actifs", value:$pro_days, inline:true},
          {name:"Compte pro — meilleur jour", value:$pro_best, inline:false}
        ]')
else
    pro_fields=$(jq -nc \
        '[{name:"Compte pro", value:"indisponible (mode autonome)", inline:false}]')
fi

fields=$(jq -nc \
    --argjson pro "$pro_fields" \
    --arg perso_total "$perso_total" \
    --arg perso_days "$perso_active_days" \
    --arg from "$FROM_DATE" \
    --arg to "$TO_DATE" \
    '[
      {name:"Période", value:($from + " → " + $to), inline:false},
      $pro[],
      {name:"Compte perso — total affiché", value:$perso_total, inline:true},
      {name:"Compte perso — jours actifs", value:$perso_days, inline:true}
    ]')

notify_discord "Résumé hebdomadaire" "Bilan des 7 derniers jours." "$COLOR_INFO" "$fields"

log "Résumé envoyé."
