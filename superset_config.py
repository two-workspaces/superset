"""Superset settings for Railway. Every value comes from a variable the entrypoint has already
checked; add your own overrides in SUPERSET_CONFIG_EXTRA (Python, run at the end of this file)."""
import os
from datetime import timedelta

from celery.schedules import crontab

env = os.environ.get


def _flag(name, default="false"):
    return env(name, default).strip().lower() in ("1", "true", "yes", "on")


# MySQL/MariaDB: PyMySQL stands in for mysqlclient (which needs a compiler and client libraries),
# so Superset lists MySQL in its connection form and plain mysql:// URIs work.
try:
    import pymysql

    pymysql.install_as_MySQLdb()
except ImportError:
    pass

SECRET_KEY = env("SUPERSET_SECRET_KEY")
# Embedded dashboards sign guest tokens with this; never leave upstream's public default.
GUEST_TOKEN_JWT_SECRET = env("SUPERSET_GUEST_TOKEN_SECRET") or SECRET_KEY

# Metadata database. TCP keepalives and a user timeout: when Postgres is redeployed its old
# address just vanishes, and without them a worker waits on a dead connection for minutes.
_db = env("DATABASE_URL", "")
_db = "postgresql+psycopg2://" + _db.split("://", 1)[1] if "://" in _db else _db
SQLALCHEMY_DATABASE_URI = _db
SQLALCHEMY_ENGINE_OPTIONS = {
    "pool_pre_ping": True,
    "connect_args": {
        "keepalives": 1,
        "keepalives_idle": 20,
        "keepalives_interval": 5,
        "keepalives_count": 3,
        "tcp_user_timeout": 30000,
        "connect_timeout": 10,
    },
}

# Redis: caches, form state, SQL Lab results, Celery and the login rate limit.
REDIS_URL = env("REDIS_URL", "")


def _cache(db, prefix, timeout=86400):
    return {
        "CACHE_TYPE": "RedisCache",
        "CACHE_DEFAULT_TIMEOUT": timeout,
        "CACHE_KEY_PREFIX": prefix,
        "CACHE_REDIS_URL": f"{REDIS_URL.rstrip('/')}/{db}",
    }


CACHE_CONFIG = _cache(1, "superset_")
DATA_CACHE_CONFIG = _cache(1, "superset_data_")
FILTER_STATE_CACHE_CONFIG = _cache(1, "superset_filter_")
EXPLORE_FORM_DATA_CACHE_CONFIG = _cache(1, "superset_explore_")
THUMBNAIL_CACHE_CONFIG = _cache(1, "superset_thumb_")

from cachelib.redis import RedisCache  # noqa: E402
import redis as _redis  # noqa: E402

# cachelib takes a ready Redis client as "host", which carries the password and db from the URL.
RESULTS_BACKEND = RedisCache(
    host=_redis.from_url(f"{REDIS_URL.rstrip('/')}/2"),
    key_prefix="superset_results_",
    default_timeout=86400,
)
RATELIMIT_STORAGE_URI = f"{REDIS_URL.rstrip('/')}/3"


class CeleryConfig:  # pylint: disable=too-few-public-methods
    broker_url = f"{REDIS_URL.rstrip('/')}/0"
    result_backend = f"{REDIS_URL.rstrip('/')}/0"
    broker_connection_retry_on_startup = True
    imports = (
        "superset.sql_lab",
        "superset.tasks.scheduler",
        "superset.tasks.thumbnails",
        "superset.tasks.cache",
        "superset.tasks.slack",
    )
    worker_prefetch_multiplier = 1
    task_acks_late = False
    task_annotations = {"sql_lab.get_sql_results": {"rate_limit": "100/s"}}
    beat_schedule = {
        "reports.scheduler": {
            "task": "reports.scheduler",
            "schedule": crontab(minute="*", hour="*"),
            "options": {"expires": 59},
        },
        "reports.prune_log": {
            "task": "reports.prune_log",
            "schedule": crontab(minute=0, hour=0),
        },
        "prune_query": {
            "task": "prune_query",
            "schedule": crontab(minute=0, hour=1, day_of_month=1),
            "kwargs": {"retention_period_days": 180},
        },
    }


CELERY_CONFIG = CeleryConfig

FEATURE_FLAGS = {
    "ALERT_REPORTS": _flag("SUPERSET_ALERTS_REPORTS", "true"),
    "DASHBOARD_RBAC": True,
    "ENABLE_TEMPLATE_PROCESSING": _flag("SUPERSET_JINJA_TEMPLATING"),
}

# Railway's edge terminates TLS and forwards one hop.
ENABLE_PROXY_FIX = True
PROXY_FIX_CONFIG = {"x_for": 1, "x_proto": 1, "x_host": 1, "x_port": 1, "x_prefix": 1}
SESSION_COOKIE_SECURE = _flag("SUPERSET_SECURE_COOKIES", "true")
SESSION_COOKIE_SAMESITE = "Lax"
# No self sign-up: the admin creates accounts (Settings > List Users).
AUTH_USER_REGISTRATION = False
PUBLIC_ROLE_LIKE = None

# Alerts and reports: links in emails point at the public address; the worker reaches the web app
# over the private network.
_public = env("SUPERSET_PUBLIC_URL", "").rstrip("/")
WEBDRIVER_BASEURL = env("SUPERSET_INTERNAL_URL", "http://localhost:8088").rstrip("/") + "/"
WEBDRIVER_BASEURL_USER_FRIENDLY = (_public or WEBDRIVER_BASEURL.rstrip("/")) + "/"
ALERT_REPORTS_NOTIFICATION_DRY_RUN = not env("SMTP_HOST") and not env("SLACK_API_TOKEN")
SMTP_HOST = env("SMTP_HOST", "localhost")
SMTP_PORT = int(env("SMTP_PORT", "587") or 587)
SMTP_USER = env("SMTP_USER", "")
SMTP_PASSWORD = env("SMTP_PASSWORD", "")
SMTP_MAIL_FROM = env("SMTP_MAIL_FROM", "") or "superset@localhost"
SMTP_STARTTLS = _flag("SMTP_STARTTLS", "true")
SMTP_SSL = _flag("SMTP_SSL")
SLACK_API_TOKEN = env("SLACK_API_TOKEN") or None

SQLLAB_TIMEOUT = int(env("SUPERSET_SQLLAB_TIMEOUT", "300") or 300)
SUPERSET_WEBSERVER_TIMEOUT = int(env("GUNICORN_TIMEOUT", "120") or 120)
SQLLAB_ASYNC_TIME_LIMIT_SEC = int(timedelta(hours=6).total_seconds())

_extra = env("SUPERSET_CONFIG_EXTRA", "")
if _extra.strip():
    exec(compile(_extra, "SUPERSET_CONFIG_EXTRA", "exec"))  # noqa: S102
