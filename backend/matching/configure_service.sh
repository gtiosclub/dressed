#!/bin/sh
set -eu
# The model is loaded before /health succeeds; an open Gunicorn socket alone is not readiness.
# Keep one instance warm for the demo. Cloud Run enforces the request deadline.
gcloud run services update dressed-fashion-matcher \
  --project=out-fitted --region=us-central1 \
  --command=gunicorn \
  --args='--bind=:8080,--workers=1,--threads=1,--timeout=0,server:app' \
  --startup-probe='httpGet.path=/health,httpGet.port=8080,timeoutSeconds=5,periodSeconds=5,failureThreshold=48' \
  --min=1 --max=1 --quiet
