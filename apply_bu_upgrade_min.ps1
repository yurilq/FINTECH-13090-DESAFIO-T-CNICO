# apply_bu_upgrade_min.ps1
$ErrorActionPreference = "Stop"

function Write-Text($Path, $Content) {
  $dir = Split-Path -Parent $Path
  if ($dir -and !(Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  $Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($Path, $Content, $Utf8NoBom)
  Write-Host ("wrote: {0}" -f $Path)
}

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

# ---------- docker-compose.yml ----------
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
Write-Text (Join-Path $root "docker-compose.yml") $compose

# ---------- .env (não sobrescreve se já existir) ----------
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
  Write-Text $envPath $envContent
} else {
  Write-Host ".env já existe; mantendo seu arquivo"
}

# ---------- postgres/init.sql ----------
$sql = @'
CREATE SCHEMA IF NOT EXISTS staging;
CREATE SCHEMA IF NOT EXISTS analytics;
'@
Write-Text (Join-Path $root "postgres\init.sql") $sql

# ---------- Airflow image ----------
$airflowDocker = @'
FROM apache/airflow:2.9.3-python3.11
USER root
RUN apt-get update && apt-get install -y --no-install-recommends build-essential gcc curl && rm -rf /var/lib/apt/lists/*
USER airflow
COPY requirements.txt /requirements.txt
RUN pip install --no-cache-dir -r /requirements.txt
'@
Write-Text (Join-Path $root "tse\airflow\Dockerfile") $airflowDocker

$airflowReq = @'
boto3==1.34.162
pandas==2.2.2
sqlalchemy==2.0.35
psycopg2-binary==2.9.9
minio==7.2.7
requests==2.32.3
dbt-core==1.8.6
dbt-postgres==1.8.6
'@
Write-Text (Join-Path $root "tse\airflow\requirements.txt") $airflowReq

$initSh = @'
#!/usr/bin/env bash
set -euo pipefail
airflow connections delete postgres_default || true
airflow connections add postgres_default --conn-uri "postgresql+psycopg2://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/${POSTGRES_DB}"
airflow connections delete transform_api || true
airflow connections add transform_api --conn-type http --conn-host "http://transform:8080"
airflow variables set USE_LOCAL "1"
airflow variables set LOCAL_GLOB "/data/*.csv"
airflow variables set BWEB_URLS ""
airflow variables set MINIO_BUCKET "${MINIO_BUCKET}"
airflow variables set MINIO_PREFIX "raw"
'@
Write-Text (Join-Path $root "tse\airflow\scripts\init_airflow.sh") $initSh

$dag = @'
import json
from datetime import datetime
from airflow import DAG
from airflow.models import Variable
from airflow.operators.empty import EmptyOperator
from airflow.providers.http.operators.http import SimpleHttpOperator
from airflow.operators.bash import BashOperator

DEFAULT_ARGS = {"owner": "data", "depends_on_past": False, "retries": 0}

with DAG(
    dag_id="tse_bu_2022_pipeline",
    start_date=datetime(2025, 1, 1),
    schedule=None,
    catchup=False,
    default_args=DEFAULT_ARGS,
    tags=["tse","bu2022"],
) as dag:

    start = EmptyOperator(task_id="start")

    use_local = Variable.get("USE_LOCAL", default_var="1") == "1"
    if use_local:
        payload = {"glob": Variable.get("LOCAL_GLOB", default_var="/data/*.csv"),
                   "prefix": Variable.get("MINIO_PREFIX", default_var="raw")}
        ingest = SimpleHttpOperator(
            task_id="ingest_local_to_minio",
            http_conn_id="transform_api",
            endpoint="/ingest_local",
            method="POST",
            data=json.dumps(payload),
            headers={"Content-Type": "application/json"},
            log_response=True,
        )
    else:
        urls = [u.strip() for u in Variable.get("BWEB_URLS", default_var="").split(",") if u.strip()]
        ingest = SimpleHttpOperator(
            task_id="ingest_download_to_minio",
            http_conn_id="transform_api",
            endpoint="/ingest",
            method="POST",
            data=json.dumps({"urls": urls, "prefix": Variable.get("MINIO_PREFIX", default_var="raw")}),
            headers={"Content-Type": "application/json"},
            log_response=True,
        )

    load = SimpleHttpOperator(
        task_id="load_minio_to_postgres_staging",
        http_conn_id="transform_api",
        endpoint="/load",
        method="POST",
        data=json.dumps({
            "bucket": Variable.get("MINIO_BUCKET", default_var="raw-data"),
            "prefix": Variable.get("MINIO_PREFIX", default_var="raw"),
            "table": "staging.bu_2022",
            "chunk_size": 100000
        }),
        headers={"Content-Type": "application/json"},
        log_response=True,
    )

    dbt_run = BashOperator(
        task_id="dbt_run",
        bash_command="cd /opt/airflow/dbt && dbt run --profiles-dir /opt/airflow/dbt --target prod",
    )

    dbt_test = BashOperator(
        task_id="dbt_test",
        bash_command="cd /opt/airflow/dbt && dbt test --profiles-dir /opt/airflow/dbt --target prod",
    )

    end = EmptyOperator(task_id="end")

    start >> ingest >> load >> dbt_run >> dbt_test >> end
'@
Write-Text (Join-Path $root "tse\airflow\dags\tse_bu_2022_pipeline.py") $dag

# ---------- Transform Service ----------
$tsDocker = @'
FROM python:3.11-slim
WORKDIR /app
ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app ./app
EXPOSE 8080
CMD ["uvicorn","app.main:app","--host","0.0.0.0","--port","8080"]
'@
Write-Text (Join-Path $root "tse\transform_service\Dockerfile") $tsDocker

$tsReq = @'
fastapi==0.115.2
uvicorn==0.30.6
pandas==2.2.2
requests==2.32.3
minio==7.2.7
boto3==1.34.162
sqlalchemy==2.0.35
psycopg2-binary==2.9.9
python-dateutil==2.9.0.post0
'@
Write-Text (Join-Path $root "tse\transform_service\requirements.txt") $tsReq

$tsMain = @'
import os, io, glob, tempfile, zipfile, pathlib, csv
from io import StringIO
from typing import List, Optional
from fastapi import FastAPI, Body
from pydantic import BaseModel
import requests
from minio import Minio
import pandas as pd
from sqlalchemy import create_engine, text

MINIO_ENDPOINT = os.environ.get("MINIO_ENDPOINT","minio")
MINIO_PORT = int(os.environ.get("MINIO_PORT","9000"))
MINIO_SECURE = os.environ.get("MINIO_SECURE","false").lower() == "true"
MINIO_ACCESS = os.environ.get("MINIO_ROOT_USER","minio")
MINIO_SECRET = os.environ.get("MINIO_ROOT_PASSWORD","minio123")
MINIO_BUCKET = os.environ.get("MINIO_BUCKET","raw-data")

PG_HOST = os.environ.get("PG_HOST","postgres")
PG_PORT = int(os.environ.get("PG_PORT","5432"))
PG_USER = os.environ.get("PG_USER","analytics")
PG_PASSWORD = os.environ.get("PG_PASSWORD","analytics")
PG_DATABASE = os.environ.get("PG_DATABASE","warehouse")

CSV_SEP = ";"
CSV_ENCODING = "latin1"

def minio_client():
    return Minio(f"{MINIO_ENDPOINT}:{MINIO_PORT}", access_key=MINIO_ACCESS, secret_key=MINIO_SECRET, secure=MINIO_SECURE)

def pg_engine():
    uri = f"postgresql+psycopg2://{PG_USER}:{PG_PASSWORD}@{PG_HOST}:{PG_PORT}/{PG_DATABASE}"
    return create_engine(uri, pool_pre_ping=True)

app = FastAPI(title="Transform Service (BU)", version="1.0.0")

class IngestRequest(BaseModel):
    urls: Optional[List[str]] = None
    prefix: str = "raw"

class IngestLocalRequest(BaseModel):
    glob: str = "/data/*.csv"
    prefix: str = "raw"

class LoadRequest(BaseModel):
    bucket: str
    prefix: str = "raw"
    table: str = "staging.bu_2022"
    chunk_size: int = 100000

@app.get("/health")
def health(): return {"status": "ok"}

@app.post("/ingest")
def ingest(payload: IngestRequest = Body(...)):
    cli = minio_client()
    if not cli.bucket_exists(MINIO_BUCKET): cli.make_bucket(MINIO_BUCKET)
    uploaded = []
    for url in payload.urls or []:
        r = requests.get(url, stream=True, timeout=180)
        r.raise_for_status()
        fname = url.split("/")[-1]
        with tempfile.NamedTemporaryFile(suffix=fname, delete=True) as tmp:
            for chunk in r.iter_content(chunk_size=1024*1024):
                if chunk: tmp.write(chunk)
            tmp.flush()
            if fname.lower().endswith(".zip"):
                with zipfile.ZipFile(tmp.name, "r") as zf:
                    for member in zf.namelist():
                        if not member.lower().endswith(".csv"): continue
                        with zf.open(member) as f:
                            data = f.read()
                            key = f"{payload.prefix}/{pathlib.Path(member).name}"
                            cli.put_object(MINIO_BUCKET, key, io.BytesIO(data), length=len(data))
                            uploaded.append(key)
            else:
                key = f"{payload.prefix}/{fname}"
                stat = os.stat(tmp.name)
                with open(tmp.name, "rb") as f:
                    cli.put_object(MINIO_BUCKET, key, f, length=stat.st_size)
                uploaded.append(key)
    return {"bucket": MINIO_BUCKET, "uploaded": uploaded}

@app.post("/ingest_local")
def ingest_local(payload: IngestLocalRequest = Body(...)):
    cli = minio_client()
    if not cli.bucket_exists(MINIO_BUCKET): cli.make_bucket(MINIO_BUCKET)
    uploaded = []
    for path in glob.glob(payload.glob):
        fname = pathlib.Path(path).name
        key = f"{payload.prefix}/{fname}"
        size = os.path.getsize(path)
        with open(path, "rb") as f:
            cli.put_object(MINIO_BUCKET, key, f, length=size)
        uploaded.append(key)
    return {"bucket": MINIO_BUCKET, "uploaded": uploaded}

@app.post("/load")
def load(payload: LoadRequest = Body(...)):
    cli = minio_client()
    engine = pg_engine()

    objects = list(cli.list_objects(payload.bucket, prefix=payload.prefix, recursive=True))
    csv_objs = [o for o in objects if o.object_name.lower().endswith(".csv")]
    if not csv_objs: return {"loaded": 0, "message": "No CSVs found"}

    with engine.begin() as conn:
        conn.execute(text('CREATE SCHEMA IF NOT EXISTS "staging"'))
        conn.execute(text('CREATE SCHEMA IF NOT EXISTS "analytics"'))
        conn.execute(text('''CREATE TABLE IF NOT EXISTS "staging"."bu_2022" (
            nr_turno integer,
            sg_uf text,
            nm_municipio text,
            ds_cargo_pergunta text,
            nr_votavel text,
            nm_votavel text,
            qt_votos integer
        );'''))
        conn.execute(text('TRUNCATE TABLE "staging"."bu_2022";'))

    total = 0
    for obj in csv_objs:
        resp = cli.get_object(payload.bucket, obj.object_name)
        for chunk in pd.read_csv(resp, sep=CSV_SEP, encoding=CSV_ENCODING, chunksize=payload.chunk_size, dtype=str):
            cols = {
                "NR_TURNO":"nr_turno",
                "SG_UF":"sg_uf",
                "NM_MUNICIPIO":"nm_municipio",
                "DS_CARGO_PERGUNTA":"ds_cargo_pergunta",
                "NR_VOTAVEL":"nr_votavel",
                "NM_VOTAVEL":"nm_votavel",
                "QT_VOTOS":"qt_votos"
            }
            chunk.columns = [c.strip().upper() for c in chunk.columns]
            keep = {src: dst for src, dst in cols.items() if src in chunk.columns}
            if not keep: continue
            tdf = chunk[list(keep.keys())].rename(columns=keep)
            if "qt_votos" in tdf.columns: tdf["qt_votos"] = pd.to_numeric(tdf["qt_votos"], errors="coerce").fillna(0).astype(int)
            if "nr_turno" in tdf.columns: tdf["nr_turno"] = pd.to_numeric(tdf["nr_turno"], errors="coerce").fillna(0).astype(int)

            buf = StringIO()
            writer = csv.writer(buf, delimiter=';', lineterminator='\n', quoting=csv.QUOTE_MINIMAL)
            for row in tdf.itertuples(index=False): writer.writerow(row)
            buf.seek(0)

            with engine.raw_connection() as raw:
                cur = raw.cursor()
                cur.copy_expert(
                    'COPY "staging"."bu_2022" (nr_turno, sg_uf, nm_municipio, ds_cargo_pergunta, nr_votavel, nm_votavel, qt_votos) FROM STDIN WITH (FORMAT CSV, DELIMITER \';\', HEADER FALSE)',
                    buf
                )
                raw.commit()
            total += len(tdf)
        resp.close(); resp.release_conn()

    return {"table":"staging.bu_2022","rows_loaded": total}
'@
Write-Text (Join-Path $root "tse\transform_service\app\main.py") $tsMain

# ---------- dbt ----------
$dbtProject = @'
name: "tse_bu_2022"
version: "1.0.0"
config-version: 2
profile: "tse_bu"
model-paths: ["models"]
target-path: "target"
clean-targets: ["target", "dbt_packages"]
models:
  tse_bu_2022:
    +materialized: table
    staging:
      +schema: staging
    marts:
      +schema: analytics
'@
Write-Text (Join-Path $root "tse\dbt\dbt_project.yml") $dbtProject

$profiles = @'
tse_bu:
  target: prod
  outputs:
    prod:
      type: postgres
      host: postgres
      user: {{ env_var('POSTGRES_USER') }}
      password: {{ env_var('POSTGRES_PASSWORD') }}
      port: 5432
      dbname: {{ env_var('POSTGRES_DB') }}
      schema: {{ env_var('DBT_SCHEMA') }}
      threads: {{ env_var('DBT_THREADS') | int }}
      keepalives_idle: 0
      connect_timeout: 10
'@
Write-Text (Join-Path $root "tse\dbt\profiles.yml") $profiles

$stg = @'
with src as (
    select
        cast(nr_turno as integer) as nr_turno,
        sg_uf,
        nm_municipio,
        ds_cargo_pergunta,
        cast(nr_votavel as varchar) as nr_votavel,
        nm_votavel,
        cast(qt_votos as integer) as qt_votos
    from staging.bu_2022
)
select * from src
'@
Write-Text (Join-Path $root "tse\dbt\models\staging\st
