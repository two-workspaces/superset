# Apache Superset's official image, pinned. One wrapper serves both Superset services of the
# template: SUPERSET_ROLE picks the web app (gunicorn) or the worker (Celery worker with the beat
# scheduler, for alerts, reports and cache jobs). The entrypoint maps Railway's variables onto
# superset_config.py, migrates the database and creates the first admin before the web app opens
# its port, and shows a page that says what to fix instead of crash-looping.
FROM apache/superset:6.1.0

USER root
# The official image ships no database drivers, not even one for its own Postgres metadata
# database. Postgres, MySQL/MariaDB and ClickHouse cover most deploys; SUPERSET_EXTRA_PACKAGES
# adds others at boot.
RUN uv pip install --no-cache --python /app/.venv/bin/python \
      psycopg2-binary==2.9.13 PyMySQL==1.2.4 clickhouse-connect==1.14.0
COPY --chmod=0755 railway-entrypoint.sh /app/railway/railway-entrypoint.sh
COPY railway-notice.py /app/railway/railway-notice.py
COPY superset_config.py /app/pythonpath/superset_config.py

ENV SUPERSET_PORT=8088 \
    PORT=8088

# Starts as root only to install SUPERSET_EXTRA_PACKAGES, then drops to the superset user.
ENTRYPOINT ["/app/railway/railway-entrypoint.sh"]
CMD []
