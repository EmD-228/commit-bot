#!/usr/bin/env bash
# Vérifie la syntaxe de tous les scripts shell du projet.
set -u
cd "$(dirname "$0")/.." || exit 1
status=0
for f in bot.sh catchup.sh cosmetic.sh weekly-summary.sh backfill.sh lib/common.sh commit-bot; do
    if bash -n "$f"; then
        echo "OK   $f"
    else
        echo "FAIL $f"
        status=1
    fi
done
exit $status
