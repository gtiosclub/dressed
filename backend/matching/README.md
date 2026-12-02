# Private fashion matcher

The callable in `../functions/catalogMatching.js` invokes this worker using Cloud Run IAM. See [catalog matching](../recognition/PRODUCT_MATCHING.md) for rollout settings, evaluation limits and index refresh steps.

Use Python 3.12. Install CPU `torch==2.5.1` and `torchvision==0.20.1` from https://download.pytorch.org/whl/cpu, then `pip install -r requirements.txt`. The Dockerfile bakes the pinned public model into the image and disables model downloads at runtime. The committed index contains catalog embeddings, not user photos or model weights.

Run `MATCHING_TEST_EXPORT=/path/to/export python -m unittest test_server -v` from this directory. Build with `gcloud builds submit --tag IMAGE_URI .`, then deploy the image to the existing private Cloud Run service with 2 CPU, 4 GiB, concurrency 1 and max instances 1; apply `sh configure_service.sh` to enforce HTTP model readiness and one warm instance. Preserve IAM authentication and the runtime identity's invoker grant.

Do **not** enable Gunicorn `--preload`: PyTorch initializes threads during model loading, and forking the initialized process caused inference requests to time out in the live smoke test. Load the model inside the worker. The deployed service explicitly uses `gunicorn --bind=:8080 --workers=1 --threads=1 --timeout=0 server:app`.

The worker watchdog is disabled per Google’s Cloud Run Python guidance; Cloud Run still enforces request deadlines. The HTTP `/health` startup probe waits for model loading before traffic is accepted.
