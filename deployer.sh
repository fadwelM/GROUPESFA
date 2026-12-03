#!/usr/bin/env bash
# À lancer dans Google Cloud Shell, depuis le dossier qui contient
# Dockerfile, app.R et smoke_test.R :   bash deployer.sh
set -euo pipefail

SERVICE="orientation-bac"
REGION="europe-west1"   # région « Tier 1 » (le quota gratuit s'applique à ces tarifs)

PROJECT="$(gcloud config get-value project 2>/dev/null)"
if [ -z "$PROJECT" ] || [ "$PROJECT" = "(unset)" ]; then
  echo "Aucun projet actif. Lance d'abord :  gcloud config set project VOTRE_ID_DE_PROJET"
  exit 1
fi
echo "Projet : $PROJECT  |  Région : $REGION"

for f in Dockerfile app.R smoke_test.R; do
  [ -f "$f" ] || { echo "Fichier manquant : $f (lance ce script depuis le bon dossier)"; exit 1; }
done

echo "== Activation des services Google nécessaires =="
gcloud services enable run.googleapis.com cloudbuild.googleapis.com artifactregistry.googleapis.com

echo "== Construction et déploiement (10 à 20 minutes la première fois) =="
gcloud run deploy "$SERVICE" \
  --source . \
  --region "$REGION" \
  --memory 2Gi \
  --cpu 1 \
  --timeout 3600 \
  --max-instances 1 \
  --min-instances 0 \
  --session-affinity \
  --execution-environment gen2 \
  --cpu-boost \
  --allow-unauthenticated

echo
echo "== Adresse de l'application =="
gcloud run services describe "$SERVICE" --region "$REGION" --format='value(status.url)'
