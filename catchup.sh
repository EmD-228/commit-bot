#!/usr/bin/env bash
#
# Catch-up Bot
#
# Tourne le matin. Vérifie les LOOKBACK_DAYS derniers jours et complète sur le
# compte perso ce qui manque.
#
# Mode sync (BOT_MODE=sync) : compare aux contributions du compte pro (cas
# typique : commits sur une feature branch hier, mergés ce matin — bot.sh les
# avait ratés, catchup.sh comble le delta).
#
# Mode standalone (BOT_MODE=standalone, défaut sans compte pro) : aucune
# requête pro. Vérifie que chaque jour des LOOKBACK_DAYS derniers jours
# contient au moins MIN_COMMITS_PER_DAY commit(s) du bot, et complète le delta.
#
# Cron suggéré (tous les jours à 07:00 UTC = 07:00 Lomé) :
#   0 7 * * * /bin/bash /<chemin-absolu>/commit-bot/catchup.sh >> bot.log 2>&1
#

set -euo pipefail

BOT_TAG="catchup"
BOT_LABEL="Catchup Bot"
# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

require_commands curl jq git
load_env
resolve_bot_mode
require_vars GITHUB_PERSO_USER GITHUB_PERSO_EMAIL GITHUB_PERSO_REPO GITHUB_PERSO_TOKEN
require_pro_vars_if_sync
LOOKBACK_DAYS="${LOOKBACK_DAYS:-7}"

# Range : hier - (LOOKBACK_DAYS - 1) → hier (on ne touche PAS aujourd'hui, c'est bot.sh)
FROM_DATE=$(date_days_ago "$LOOKBACK_DAYS" "%Y-%m-%d")
TO_DATE=$(date_days_ago 1 "%Y-%m-%d")

log "Repo cible   : $GITHUB_PERSO_USER/$GITHUB_PERSO_REPO"
log "Période      : $FROM_DATE → $TO_DATE"

# --- Contributions pro par jour (mode sync uniquement, incluant les jours à 0) ---
if [ "$BOT_MODE" = "sync" ]; then
    response=$(query_contributions "$GITHUB_PRO_USER" "$GITHUB_PRO_TOKEN" \
        "${FROM_DATE}T00:00:00${TZ_OFFSET}" "${TO_DATE}T23:59:59${TZ_OFFSET}" \
        "contributionCalendar{weeks{contributionDays{date contributionCount}}}")
    pro_days=$(echo "$response" | jq -r --arg from "$FROM_DATE" --arg to "$TO_DATE" '
        .data.user.contributionsCollection.contributionCalendar.weeks[].contributionDays[]
        | select(.date >= $from and .date <= $to)
        | "\(.date) \(.contributionCount)"
    ')
else
    # Standalone : pas de source pro. On construit la liste des jours à
    # vérifier ; la cible par jour sera MIN_COMMITS_PER_DAY (plus bas).
    pro_days=""
    d=$LOOKBACK_DAYS
    while [ "$d" -ge 1 ]; do
        pro_days="${pro_days}$(date_days_ago "$d" "%Y-%m-%d") 0"$'\n'
        d=$((d - 1))
    done
fi

# --- Clone cible (sert au comptage ET aux commits à créer) ---
prepare_target_clone

# --- Commits perso déjà présents, par jour (date d'auteur, heure locale) ---
# Compté sur TOUT l'historique local. Surtout pas via `?since=` de l'API (ni
# `git log --since`) : le parcours s'arrête au premier commit plus ancien, et
# un backfill empile justement des commits anciens au sommet de l'historique
# → tout compterait 0 et on recréerait des commits déjà présents.
#
# Stdin : "YYYY-MM-DD sujet" ; $1 : sujets acceptés (un par ligne)
# Stdout : "YYYY-MM-DD n" pour les commits dont le sujet est dans la liste
count_by_day() {
    SUBJECTS="$1" awk '
        BEGIN { n = split(ENVIRON["SUBJECTS"], a, "\n"); for (i = 1; i <= n; i++) ok[a[i]] = 1 }
        { s = substr($0, 12); if (s in ok) c[$1]++ }
        END { for (d in c) print d, c[d] }'
}
# Commits du bot (bot.sh / catchup.sh / backfill.sh)
bot_counts=$(git log --author="<${GITHUB_PERSO_EMAIL}>" --format='%ad %s' --date=format-local:%Y-%m-%d \
    | count_by_day "$(printf '%s\n' "${COMMIT_MESSAGES[@]}")")
# Commits squash des PRs de cosmetic.sh (auteur fixé par GitHub au merge : pas de filtre --author)
# Utile uniquement en mode sync (les PRs cosmetic ne sont créées qu'en sync).
if [ "$BOT_MODE" = "sync" ]; then
    cosmetic_counts=$(git log --format='%ad %s' --date=format-local:%Y-%m-%d \
        | count_by_day "$(printf '%s\n' "${PR_TITLES[@]}")")
else
    cosmetic_counts=""
fi
lookup() {
    echo "$1" | awk -v d="$2" '$1 == d { n = $2 } END { print n + 0 }'
}

# --- Détecte deltas ---
# Mode sync : même règle que bot.sh — commits = pro − 2 × PRs cosmetic du jour,
# plafonné. Ici on prend les PRs cosmetic RÉELLEMENT créées : si cosmetic.sh a
# raté un jour, ses contributions sont complétées en commits.
# Mode standalone : cible = MIN_COMMITS_PER_DAY par jour (plafonné par
# MAX_COMMITS_PER_DAY), aucune référence au compte pro.
declare -a plan_day plan_delta
total_to_create=0

while read -r day pro_count; do
    [ -z "$day" ] && continue
    pro_count=${pro_count:-0}
    prs=$(lookup "$cosmetic_counts" "$day")
    if [ "$BOT_MODE" = "sync" ]; then
        target=$((pro_count - 2 * prs))
    else
        target=$MIN_COMMITS_PER_DAY
    fi
    [ "$target" -lt 0 ] && target=0
    [ "$target" -gt "$MAX_COMMITS_PER_DAY" ] && target=$MAX_COMMITS_PER_DAY
    perso_count=$(lookup "$bot_counts" "$day")
    delta=$((target - perso_count))
    if [ "$delta" -gt 0 ]; then
        log "  $day : pro=$pro_count PRs cosmetic=$prs → cible $target commit(s), perso=$perso_count → manque $delta"
        plan_day+=("$day")
        plan_delta+=("$delta")
        total_to_create=$((total_to_create + delta))
    else
        log "  $day : pro=$pro_count PRs cosmetic=$prs → cible $target commit(s), perso=$perso_count → OK"
    fi
done <<< "$pro_days"

if [ "$total_to_create" -eq 0 ]; then
    log "Tout est à jour. Rien à rattraper."
    notify_discord "Catchup Bot — No-op" "Les ${LOOKBACK_DAYS} derniers jours sont déjà à jour ($BOT_MODE)." "$COLOR_NOOP" \
        "$(jq -nc --arg p "$FROM_DATE → $TO_DATE" '[{name:"Période vérifiée", value:$p, inline:false}]')"
    exit 0
fi

log "Total à créer : $total_to_create commit(s) répartis sur ${#plan_day[@]} jour(s)"

# --- Création des commits manquants ---
for idx in "${!plan_day[@]}"; do
    commit_spread_over_day "${plan_day[$idx]}" "${plan_delta[$idx]}"
done

push_target

log "Terminé : $total_to_create commit(s) catch-up créés sur ${#plan_day[@]} jour(s)"

# --- Notif Discord ---
days_summary=""
for idx in "${!plan_day[@]}"; do
    days_summary="${days_summary}${plan_day[$idx]} +${plan_delta[$idx]}, "
done
days_summary="${days_summary%, }"

success_fields=$(jq -nc \
    --arg created "$total_to_create" \
    --arg days "${#plan_day[@]}" \
    --arg detail "$days_summary" \
    --arg repo "$GITHUB_PERSO_USER/$GITHUB_PERSO_REPO" \
    --arg mode "$BOT_MODE" \
    '[{name:"Mode", value:$mode, inline:true},
      {name:"Commits rattrapés", value:$created, inline:true},
      {name:"Jours concernés", value:$days, inline:true},
      {name:"Détail", value:$detail, inline:false},
      {name:"Repo cible", value:$repo, inline:false}]')
notify_discord "Catchup Bot — Daily" "Rattrapage des contributions oubliées ($BOT_MODE)." "$COLOR_SUCCESS" "$success_fields"
