#!/usr/bin/env bash
# Lance la suite de tests du projet et journalise la sortie dans tests/out.log.
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1

{
    echo "== Syntaxe =="
    bash ./check-syntax.sh
    echo
    echo "== Repli sans compte pro =="
    bash ./test-fallback.sh
} > out.log 2>&1

cat out.log
exit $?
