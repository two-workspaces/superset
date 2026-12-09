# Deploy and Host Apache Superset on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/superset-server?referralCode=sLjDXb&utm_medium=integration&utm_source=button&utm_campaign=superset)

[Apache Superset](https://github.com/apache/superset) is the open-source business intelligence platform: connect your databases and warehouses, explore data without code or write SQL in SQL Lab, and build interactive dashboards from 40+ chart types, with row-level security, roles and scheduled alerts and reports. This template runs Superset 6 from the official image as a web app and a Celery worker, on its own Postgres and Redis, with the admin created for you and drivers for Postgres, MySQL and ClickHouse built in.

## About Hosting Apache Superset

- **The production layout.** Four services: **Superset** (the web app and REST API under gunicorn), **Worker** (Celery with the beat scheduler: alerts and reports, async SQL Lab queries, cache warm-up and nightly cleanup), **Postgres** (Superset's metadata: dashboards, charts, saved queries, users, encrypted connection passwords) and **Redis** (chart and query cache, dashboard filter state, SQL Lab results and the Celery queue).
- **Yours from the first second.** The database is migrated, the first admin is created from `SUPERSET_ADMIN_USERNAME` and a generated `SUPERSET_ADMIN_PASSWORD`, and roles and permissions are synced before the web app opens its port. There is no default `admin:admin`, self-registration is off, and anonymous visitors see only the login page; logins are rate-limited.
- **Secrets generated.** `SUPERSET_SECRET_KEY`, which signs sessions and encrypts the passwords of the databases you connect, is generated at deploy and shared with the Worker by reference. Upstream's public default keys are never used.
- **Drivers included.** The official image ships no database drivers at all; this one adds Postgres, MySQL/MariaDB and ClickHouse, and `SUPERSET_EXTRA_PACKAGES` installs more (Snowflake, BigQuery, Trino, DuckDB…) at boot.
- **A clear page instead of a crash loop.** If the secret key, the admin login, the database or Redis URL is malformed, or a service has too little memory, the Superset service shows a page saying what to fix and the Worker waits quietly with the reason in its logs.

## Common Use Cases

- Self-hosted dashboards for a team or customers on top of Postgres, MySQL, ClickHouse or a warehouse
- A SQL IDE (SQL Lab) for analysts, with saved queries, results history and CSV export
- Scheduled reports and threshold alerts sent by email or Slack
- A Tableau, Looker or Power BI alternative without per-seat licences

## Dependencies for Apache Superset Hosting

- Postgres (included)
- Redis (included)

### Deployment Dependencies

- [Apache Superset on GitHub](https://github.com/apache/superset)
- [Superset documentation](https://superset.apache.org/docs/intro)
- [Template source on GitHub](https://github.com/two-workspaces/superset)

### Implementation Details

**Sign in.** Wait for the first deploy (the Superset service migrates the database and builds the permissions first, two to four minutes), open the Superset service's domain and log in with `SUPERSET_ADMIN_USERNAME` and `SUPERSET_ADMIN_PASSWORD` from its **Variables** tab. Change the password under **Settings > Info** afterwards; editing the variable later has no effect. Add people under **Settings > List Users** and give them the Alpha or Gamma role.

**Connect a database.** **Settings > Database Connections > + Database**, then pick PostgreSQL, MySQL or ClickHouse Connect. A database in the same Railway project is reachable on its private address, e.g. `postgresql://user:password@postgres.railway.internal:5432/db` (use another database than Superset's own metadata one). Passwords you save are encrypted with `SUPERSET_SECRET_KEY`. For other engines set `SUPERSET_EXTRA_PACKAGES` on the Superset service to the pip packages Superset's docs list for them (e.g. `snowflake-sqlalchemy`, `sqlalchemy-bigquery`, `trino`, `duckdb-engine`), space separated, and deploy both services: the Worker references the variable.

**Alerts and reports.** Enabled out of the box: **Settings > Alerts & reports**. They need a way out: set `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_PASSWORD` and `SMTP_MAIL_FROM` on the Superset service (Railway opens outbound SMTP on the Pro plan; otherwise use an email API's SMTP relay on a non-standard port), or a Slack token with `SUPERSET_CONFIG_EXTRA` (below). Until one is set, schedules run and log what they would have sent. Reports go out as CSV or text; this image has no headless browser, so PNG and PDF screenshots of dashboards are not available.

**Async queries.** To run long SQL Lab queries on the Worker instead of the web app, edit the database, open **Advanced > Performance** and tick **Asynchronous query execution**. Results are kept in Redis for a day.

**Memory.** Measured on Railway: at rest the Superset service uses about 0.25-0.35 GB, the Worker 0.4-0.6 GB, Postgres 0.15-0.3 GB and Redis under 0.15 GB, so the stack sits at roughly 0.8-1.3 GB in total. Every service fits the 0.5 GB per-service limit of the Free and Trial plans: the first boot (all migrations) and 1,200 mixed dashboard, chart and SQL Lab requests, 8 at a time, ran at 0.5 GB with no restarts. The web app runs one gunicorn process with 20 threads (`SERVER_WORKER_AMOUNT` and `SERVER_THREADS_AMOUNT` change it; each extra process adds about 0.2 GB). The Worker runs two forked task processes when it has 1.1 GB or more and four threads in one process below that (`CELERY_POOL` and `CELERY_CONCURRENCY` change it). The Superset service refuses to start under 450 MB and the Worker under 400 MB, with a page saying so (`MEMORY_CHECK=false` overrides). Big dashboards and large query results use more: give the Superset service more memory if pages get slow.

**More settings.** Anything else in Superset's `superset_config.py` can be set by putting Python in `SUPERSET_CONFIG_EXTRA` on both services (e.g. `FEATURE_FLAGS["EMBEDDED_SUPERSET"] = True` or `SLACK_API_TOKEN = "xoxb-…"`); it runs after the template's settings. `SUPERSET_JINJA_TEMPLATING=true` turns on Jinja in SQL.

**Custom domain.** Add it to the Superset service and set `SUPERSET_PUBLIC_URL` to `https://your.domain` so links in emails point at it.

**Upgrades.** The image is pinned to a Superset release; the template repo moves it forward and the Superset service runs `superset db upgrade` and `superset init` on every boot, so redeploying after an update upgrades the database. The Worker waits until the migration is done.

## Why Deploy Apache Superset on Railway?

Railway is a singular platform to deploy your infrastructure stack. Railway will host your infrastructure so you don't have to deal with configuration, while allowing you to vertically and horizontally scale it.

By deploying Apache Superset on Railway, you are one step closer to supporting a complete full-stack application with minimal burden. Host your servers, databases, AI agents, and more on Railway.

---

Apache Superset, Superset, and the Superset logo are trademarks of The Apache Software Foundation. This template is a community deployment of the official Apache Superset image and is not endorsed by or affiliated with the Apache Software Foundation.
