# Fail on 1st error
set -e

echo "Setting up swirl";
python manage.py collectstatic --noinput
es_version=${SWIRL_ES_VERSION:-8}
if [ "$es_version" -eq 7 ]; then
  echo "Installing ES version 7"
  echo "Install elasticsearch downgrade to 7.17.12"
  pip install elasticsearch==7.17.12
fi
echo "msal and oauth config loading";
mkdir -p /app/static/api/config;
python swirl.py config_default_api_settings

echo "msal and oauth config loading completed";
echo '*** Holding for 30s';
sleep 30;

# SWIRL 5 set-up. Each step is safe to repeat, and a failure is a warning: a
# SWIRL 4 image does not have these commands, and search works without the
# Semantic Cache.
# Search-only mode (SWIRL_SEARCH_ONLY): keep the local Ollama AI Provider rows
# inactive. Does nothing when the mode is off.
if ! python manage.py search_only_sync; then
  echo "WARNING: search_only_sync did not run; AI Provider rows were not synced to SWIRL_SEARCH_ONLY" >&2
fi
# The Semantic Cache's Qdrant collections and its storage bucket.
if ! python manage.py init_qdrant; then
  echo "WARNING: init_qdrant failed - Semantic Cache collections not initialized; cache queries will be unavailable" >&2
fi
if ! python manage.py init_storage; then
  echo "WARNING: init_storage failed - cache document storage bucket not initialized" >&2
fi


if [ "$USE_SEPARATE_CELERY_WORKER" == "true" ]; then
    echo "Separate Celery Worker Pods";
    COMPONENTS=celery-beats
else
    COMPONENTS="celery-worker celery-beats celery-healthcheck-worker"
    # "celery-worker" stands for the search, page-fetch, interactive and
    # maintenance workers (and the search orchestrator when it is on). It does
    # not include SWIRL 5's corpus worker, so name that one where the image
    # has it; without it nothing consumes the corpus queue and documents are
    # never indexed into the Semantic Cache. swirl.py lists the services it
    # can start; the image ships the swirl package compiled, so that is the
    # one source file to look in.
    if grep -q "celery-corpus-worker" swirl.py 2>/dev/null; then
        COMPONENTS="$COMPONENTS celery-corpus-worker"
    fi
fi
python swirl.py start $COMPONENTS
daphne -b 0.0.0.0 -p 8000 swirl_server.asgi:application