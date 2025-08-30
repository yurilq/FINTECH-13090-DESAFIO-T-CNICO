# apply_bu_upgrade_fix.ps1
$ErrorActionPreference = "Stop"

# === utils ===
function Write-File([string]$Path, [string]$Content) {
  $dir = Split-Path -Parent $Path
  if ($dir -and !(Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  $Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($Path, $Content, $Utf8NoBom)
  Write-Host ("✔ wrote {0}" -f $Path)
}

# === dirs (não sobrescreve nada seu) ===
$root = Get-Location
$dirs = @(
  "postgres",
  "tse\airflow\dags",
  "tse\airflow\scripts",
  "tse\transform_service\app",
  "tse\dbt\models\staging",
  "tse\dbt\models\marts",
  "tse\sample_data"
)
foreach ($d in $dirs) { New-Item -ItemType Directory -Force -Path (Join-Path $root $d) | Out-Null }

# === docker-compose.yml (here-string literal) ===
$compose = @'
version: "3.9"

services:
  postgres:
    image: postgres:15
    container_name: bu_postgres
    environment:
      POSTGRES_USER: ${POSTGRES_USER}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: ${POSTGRES_DB}
    ports:
      - "5432:5432"
    volumes:
      - pgdata:/var/lib/postgresql/data
      - ./postgres/init.sql:/docker-entrypoint-initdb.d/init.sql:ro
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U ${POSTGRES_USER} -d ${POSTGRES_DB}"]
      interval: 10s
      timeout: 5s
      retries: 5

  minio:
    image: minio/minio:RELEASE.2025-01-20T08-10-18Z
    container_name: bu_minio
    command: server /data --console-address ":9001"
    environment:
      MINIO_ROOT_USER: ${MINIO_ROOT_USER}
      MINIO_ROOT_PASSWORD: ${MINIO_ROOT_PASSWORD}
    ports:
      - "9000:9000"
      - "9001:9001"
    volumes:
      - minio_data:/data
    healthcheck:
      test: ["CMD", "curl", "-f", "http://localhost:9000/minio/health/live"]
      interval: 10s
      timeout: 5s
      retries: 5

  minio-setup:
    image: minio/mc:RELEASE.2025-01-20T16-56-28Z
    container_name: bu_minio_setup
    depends_on:
      minio:
        condition: service_healthy
    entrypoint: >
      /bin/sh -c "
      mc alias set local http://minio:9000 ${MINIO_ROOT_USER} ${MINIO_ROOT_PASSWORD} &&
      mc mb -p local/${MINIO_BUCKET} || true &&
      mc policy set public local/${MINIO_BUCKET} || true &&
      exit 0
      "

  transform:
    build: ./tse/transform_service
    container_name: bu_transform
    env_file: .env
    environment:
      MINIO_ENDPOINT: minio
      MINIO_PORT: 9000
      MINIO_SECURE: "false"
      PG_HOST: postgres
      PG_PORT: ${POSTGRES_PORT}
      PG_USER: ${POSTGRES_USER}
      PG_PASSWORD: ${POSTGRES_PASSWORD}
      PG_DATABASE: ${POSTGRES_DB}
      MINIO_BUCKET: ${MINIO_BUCKET}
    ports:
      - "8081:8080"
    volumes:
      - ./tse/sample_data:/data:ro
    depends_on:
      postgres:
        condition: service_healthy
      minio-setup:
        condition: service_completed_successfully

  airflow-webserver:
    build: ./tse/airflow
    container_name: bu_airflow_web
    env_file: .env
    environment:
      AIRFLOW__CORE__EXECUTOR: LocalExecutor
      AIRFLOW__CORE__FERNET_KEY: "F1Ck6fQWqS6c1Q0G3wtl7jXk7c6s7x5N"
      AIRFLOW__DATABASE__SQL_ALCHEMY_CONN: postgresql+psycopg2://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/${POSTGRES_DB}
      DBT_PROFILES_DIR: /opt/airflow/dbt
    ports:
      - "8080:8080"
    volumes:
      - ./tse/airflow/dags:/opt/airflow/dags
      - ./tse/airflow/scripts:/opt/airflow/scripts
      - ./tse/dbt:/opt/airflow/dbt
      - airflow_logs:/opt/airflow/logs
    depends_on:
      postgres:
        condition: service_healthy
      transform:
        condition: service_started
    command: >
      bash -lc "
      airflow db migrate &&
      airflow users create --username ${AIRFLOW_ADMIN_USER} --password ${AIRFLOW_ADMIN_PASSWORD} --firstname Admin --lastname User --role Admin --email admin@example.com || true &&
      bash /opt/airflow/scripts/init_airflow.sh &&
      exec airflow webserver
      "

  airflow-scheduler:
    build: ./tse/airflow
    container_name: bu_airflow_sched
    env_file: .env
    environment:
      AIRFLOW__CORE__EXECUTOR: LocalExecutor
      AIRFLOW__CORE__FERNET_KEY: "F1Ck6fQWqS6c1Q0G3wtl7jXk7c6s7x5N"
      AIRFLOW__DATABASE__SQL_ALCHEMY_CONN: postgresql+psycopg2://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/${POSTGRES_DB}
      DBT_PROFILES_DIR: /opt/airflow/dbt
    volumes:
      - ./tse/airflow/dags:/opt/airflow/dags
      - ./tse/airflow/scripts:/opt/airflow/scripts
      - ./tse/dbt:/opt/airflow/dbt
      - airflow_logs:/opt/airflow/logs
    depends_on:
      airflow-webserver:
        condition: service_started
    command: >
      bash -lc "exec airflow scheduler"

volumes:
  pgdata:
  minio_data:
  airflow_logs:
'@
Write-File (Join-Path $root "docker-compose.yml") $compose

# === .env (somente cria se não existir; senão, não mexe) ===
$envPath = Join-Path $root ".env"
if (-not (Test-Path $envPath)) {
  $envContent = @'
MINIO_ROOT_USER=minio
MINIO_ROOT_PASSWORD=minio123
MINIO_BUCKET=raw-data
MINIO_URL=http://minio:9000
MINIO_REGION=us-east-1

POSTGRES_USER=analytics
POSTGRES_PASSWORD=analytics
POSTGRES_DB=warehouse
POSTGRES_PORT=5432

AIRFLOW_UID=50000
AIRFLOW_GID=0
AIRFLOW__CORE__LOAD_EXAMPLES=False
AIRFLOW__WEBSERVER__RBAC=True
AIRFLOW_ADMIN_USER=admin
AIRFLOW_ADMIN_PASSWORD=admin

DBT_SCHEMA=analytics
DBT_THREADS=4
'@
  Write-File $envPath $envContent
} else {
  Write-Host "ℹ .env já existe — mantendo seu arquivo" -ForegroundColor Yellow
}

# === postgres/init.sql ===
$sql = @'
CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS analytics;
'@
Write-File (Join-Path $root "postgres\init.sql") $sql

# === Airflow image ===
$airflowDocker = @'
FROM apache/airflow:2.9.3-python3.11
USER root
RUN apt-get update && apt-get install -y --no-install-recommends build-essential gcc curl && rm -rf /var/lib/apt/lists/*
USER airflow
COPY requirements.txt /requirements.txt
RUN pip install --no-cache-dir
