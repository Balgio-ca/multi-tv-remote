#!/usr/bin/env sh
# Extrait salon-tv/ dans son propre dépôt EN CONSERVANT L'HISTORIQUE.
#
# À lancer depuis la racine du dépôt mancave, une fois le travail en cours
# committé (le split ne voit que l'historique committé) :
#
#   sh salon-tv/extras/extract-repo.sh
#
# Le script est en lecture seule vis-à-vis de tes branches : il crée seulement
# la branche locale `salon-tv-standalone` (supprimable avec `git branch -D`).
# Le push vers un nouveau dépôt distant reste une étape manuelle, volontaire —
# voir les instructions affichées à la fin.
set -eu

if [ ! -d salon-tv ] || [ ! -d .git ]; then
  echo "Erreur : à lancer depuis la racine du dépôt (le dossier contenant salon-tv/)." >&2
  exit 1
fi

# `git diff HEAD` ne voit QUE les fichiers déjà suivis : sans le second test,
# des fichiers jamais committés (une fonctionnalité entière) passeraient le
# garde-fou et produiraient une branche extraite amputée — précisément ce que
# ce script prétend empêcher. `git status --porcelain` liste aussi les
# non-suivis.
if [ -n "$(git status --porcelain -- salon-tv)" ]; then
  echo "Erreur : des changements non committés (ou des fichiers non suivis) existent sous salon-tv/ :" >&2
  git status --short -- salon-tv >&2
  echo "Committe-les d'abord, sinon la branche extraite ne les contiendra pas." >&2
  exit 1
fi

# Ne réécrit que les commits touchant salon-tv/, racine du nouveau dépôt.
git subtree split --prefix=salon-tv -b salon-tv-standalone

echo
echo "Branche « salon-tv-standalone » créée. Pour finir, dans un dossier séparé :"
echo
echo "  git init deck && cd deck"
echo "  git pull \"$(pwd)\" salon-tv-standalone"
echo "  git branch -m main"
echo "  # créer le dépôt vide sur GitHub, puis :"
echo "  git remote add origin git@github.com:Balgio-ca/deck.git"
echo "  git push -u origin main"
echo
echo "Vérifie ensuite : npm install && npm test, puis supprime salon-tv/ du"
echo "dépôt mancave dans un commit dédié."
