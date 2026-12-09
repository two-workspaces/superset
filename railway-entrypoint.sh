#!/usr/bin/env bash
# Railway entrypoint for Apache Superset. One image, two services: SUPERSET_ROLE says which.
#  - web: migrates the metadata database, creates the first admin (first boot only), syncs roles
#    and permissions, then opens the public port (gunicorn).
#  - worker: Celery worker with the beat scheduler embedded: alerts and reports, async SQL Lab
#    queries, cache warm-up and the nightly pruning jobs.
# Bad variables or too little memory give a page (web) or a log line and an idle process (worker)
# instead of a crash loop.
set -u
ROLE="${SUPERSET_ROLE:-web}"
HERE=/app/railway

notice() {
	echo "railway: $1" >&2
	if [ "$ROLE" = web ]; then
		exec python3 "$HERE/railway-notice.py" "$1"
	fi
	echo "railway: this service stays idle until that is fixed." >&2
	exec sleep infinity
}

# Root only to install extra database drivers into the image's venv, then drop to superset.
if [ "$(id -u)" = 0 ]; then
	if [ -n "${SUPERSET_EXTRA_PACKAGES:-}" ]; then
		echo "railway: installing SUPERSET_EXTRA_PACKAGES: $SUPERSET_EXTRA_PACKAGES"
		# shellcheck disable=SC2086
		uv pip install --no-cache --python /app/.venv/bin/python $SUPERSET_EXTRA_PACKAGES \
			|| notice "Installing SUPERSET_EXTRA_PACKAGES ($SUPERSET_EXTRA_PACKAGES) failed; see the deploy logs. Fix the package names (pip syntax, space separated) or clear the variable."
	fi
	exec setpriv --reuid=1000 --regid=1000 --clear-groups env HOME=/app/superset_home USER=superset "$0" "$@"
fi

case "$ROLE" in
	web | worker) ;;
	*) ROLE=web; notice "SUPERSET_ROLE must be web or worker (got '${SUPERSET_ROLE}')." ;;
esac

# --- variables -------------------------------------------------------------------------
[[ "${DATABASE_URL:-}" =~ ^postgres(ql)?://[^:/@]+:[^@]*@[^/]+/[^/?]+ ]] \
	|| notice "DATABASE_URL must be the bundled Postgres URL (postgresql://user:password@host:5432/db). The template wires it to \${{Postgres.DATABASE_URL}}; restore it."
[[ "${REDIS_URL:-}" =~ ^rediss?://[^/]+$ ]] \
	|| notice "REDIS_URL must be the bundled Redis URL (redis://default:password@host:6379, no database number). The template wires it to \${{Redis.REDIS_URL}}; restore it."
[ "$(printf %s "${SUPERSET_SECRET_KEY:-}" | wc -c)" -ge 32 ] \
	|| notice "SUPERSET_SECRET_KEY must be at least 32 characters and the same on both Superset services (the Worker references the Superset service's value). Never change it once set: it encrypts the saved database passwords."
if [ "$ROLE" = web ]; then
	[[ "${SUPERSET_ADMIN_USERNAME:-}" =~ ^[A-Za-z0-9._@-]{1,64}$ ]] \
		|| notice "SUPERSET_ADMIN_USERNAME must be 1-64 letters, digits or . _ @ - (the first admin's login)."
	[ "$(printf %s "${SUPERSET_ADMIN_PASSWORD:-}" | wc -c)" -ge 12 ] \
		|| notice "SUPERSET_ADMIN_PASSWORD must be at least 12 characters."
	[[ "${SUPERSET_ADMIN_EMAIL:-}" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] \
		|| notice "SUPERSET_ADMIN_EMAIL must be an email address."
fi

# --- memory ----------------------------------------------------------------------------
case "$ROLE" in
	web) min_mb=450 ;;
	*) min_mb=400 ;;
esac
min_mb="${MIN_MEMORY_MB:-$min_mb}"
mem_mb=0
if [ -r /sys/fs/cgroup/memory.max ] && [[ "$(cat /sys/fs/cgroup/memory.max)" =~ ^[0-9]+$ ]]; then
	mem_mb=$(( $(cat /sys/fs/cgroup/memory.max) / 1048576 ))
fi
if [ "$mem_mb" -gt 0 ] && [ "${MEMORY_CHECK:-true}" != false ] && [ "$mem_mb" -lt "$min_mb" ]; then
	notice "The Superset $ROLE needs at least $min_mb MB of memory and this service has $mem_mb MB. Raise the memory limit in the service's Settings, or set MEMORY_CHECK=false to try anyway."
fi
echo "railway: role $ROLE, ${mem_mb:-unlimited} MB memory limit"

# --- wait for Postgres and Redis ----------------------------------------------------------
python3 - <<'PY' || notice "Postgres or Redis did not answer within 5 minutes (see the deploy logs). Check that both services are running, then redeploy."
import os, sys, time
import psycopg2, redis
deadline = time.time() + 300
for name, probe in (
    ("Postgres", lambda: psycopg2.connect(os.environ["DATABASE_URL"], connect_timeout=5).close()),
    ("Redis", lambda: redis.from_url(os.environ["REDIS_URL"], socket_connect_timeout=5).ping()),
):
    while True:
        try:
            probe()
            break
        except Exception as e:  # noqa: BLE001
            if time.time() > deadline:
                print(f"railway: {name}: {e}", file=sys.stderr)
                sys.exit(1)
            time.sleep(2)
PY

# --- run the component ---------------------------------------------------------------
cd /app
case "$ROLE" in
web)
	echo "railway: migrating the metadata database"
	superset db upgrade || notice "superset db upgrade failed (see the deploy logs). Usually DATABASE_URL doesn't match the Postgres service; fix it and redeploy."
	users=$(python3 -c 'import os,psycopg2;c=psycopg2.connect(os.environ["DATABASE_URL"]).cursor();c.execute("SELECT count(*) FROM ab_user");print(c.fetchone()[0])' 2>/dev/null)
	if [ "$users" = 0 ]; then
		echo "railway: no users yet, creating the admin $SUPERSET_ADMIN_USERNAME"
		superset fab create-admin --username "$SUPERSET_ADMIN_USERNAME" --email "$SUPERSET_ADMIN_EMAIL" \
			--firstname Superset --lastname Admin --password "$SUPERSET_ADMIN_PASSWORD" >/dev/null \
			|| notice "Creating the first admin failed (see the deploy logs). Redeploy to try again."
	elif ! [[ "$users" =~ ^[0-9]+$ ]]; then
		notice "Could not read the users table after the migration (see the deploy logs)."
	fi
	echo "railway: syncing roles and permissions"
	superset init || notice "superset init failed (see the deploy logs). Redeploy to try again."
	# "[::]" is dual-stack under gunicorn: the healthcheck comes over IPv4, the Worker over the
	# private network. Keep-alive outlasts the edge's idle connections: with upstream's 2 s, the
	# edge reused connections gunicorn had just closed and answered 502 (2 in 1,200 under load).
	# Railway's memory.max is the plan's ceiling, not what a deployer means to pay for, so the
	# defaults stay small: one process of 20 threads (~0.25 GB) serves a team.
	workers="${SERVER_WORKER_AMOUNT:-}"
	[[ "$workers" =~ ^[1-9][0-9]*$ ]] || workers=1
	echo "railway: starting gunicorn with $workers worker(s) x ${SERVER_THREADS_AMOUNT:-20} threads"
	exec gunicorn --bind "[::]:${PORT:-8088}" --access-logfile - --error-logfile - \
		--workers "$workers" --worker-class gthread --threads "${SERVER_THREADS_AMOUNT:-20}" \
		--timeout "${GUNICORN_TIMEOUT:-120}" --keep-alive "${GUNICORN_KEEPALIVE:-75}" --max-requests 2000 --max-requests-jitter 200 \
		--limit-request-line 0 --limit-request-field_size 0 --forwarded-allow-ips '*' \
		"superset.app:create_app()"
	;;
worker)
	echo "railway: waiting for the Superset service to finish migrating the database"
	ok=
	for _ in $(seq 1 120); do
		if superset db current 2>/dev/null | grep -q '(head)'; then ok=1; break; fi
		sleep 10
	done
	[ -n "$ok" ] || notice "The database is not migrated yet after 20 minutes. Check the Superset service's deploy logs, then redeploy this service."
	# Each Celery process is ~0.19 GB and the embedded beat is one more. Under ~1.1 GB the tasks run
	# as threads in one process (fits 0.5 GB); above, two forked processes, as upstream runs it.
	pool=prefork; conc=2
	if [ "$mem_mb" -gt 0 ] && [ "$mem_mb" -lt 1100 ]; then pool=threads; conc=4; fi
	[ -n "${CELERY_POOL:-}" ] && pool="$CELERY_POOL"
	[[ "${CELERY_CONCURRENCY:-}" =~ ^[1-9][0-9]*$ ]] && conc="$CELERY_CONCURRENCY"
	case "$pool" in prefork | threads | solo) ;; *) notice "CELERY_POOL must be prefork, threads or solo (got '$pool')." ;; esac
	echo "railway: Celery worker + beat, $conc task slot(s) in the $pool pool (CELERY_POOL and CELERY_CONCURRENCY change it)"
	extra=(); [ "$pool" = prefork ] && extra=(--max-tasks-per-child 128)
	exec celery --app=superset.tasks.celery_app:app worker --beat --schedule /tmp/celerybeat-schedule \
		--pool "$pool" --concurrency "$conc" "${extra[@]}" -O fair --loglevel INFO
	;;
esac
