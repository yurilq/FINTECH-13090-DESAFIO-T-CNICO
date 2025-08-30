# aplica apenas dbt + DAG (seguro rodar várias vezes)
$ErrorActionPreference = "Stop"

function W($Path, [string]$Content) {
  $dir = Split-Path -Parent $Path
  if ($dir -and !(Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
  Set-Content -Path $Path -Value $Content -Encoding UTF8
  Write-Host ("wrote: {0}" -f $Path)
}

# ----- diretórios -----
$dirs = @(
  "tse\dbt\models\staging",
  "tse\dbt\models\marts",
  "tse\airflow\dags"
)
foreach ($d in $dirs) { if (!(Test-Path $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null } }

# ----- dbt/dbt_project.yml -----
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
W "tse\dbt\dbt_project.yml" $dbtProject

# ----- dbt/profiles.yml -----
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
W "tse\dbt\profiles.yml" $profiles

# ----- models/staging/stg_bu_votes.sql -----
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
W "tse\dbt\models\staging\stg_bu_votes.sql" $stg

# ----- marts/fct_eleicao.sql -----
$fct = @'
select
  s.nr_turno,
  s.sg_uf,
  s.nm_municipio,
  s.ds_cargo_pergunta as ds_cargo,
  s.nr_votavel,
  s.nm_votavel,
  s.qt_votos
from {{ ref('stg_bu_votes') }} s
'@
W "tse\dbt\models\marts\fct_eleicao.sql" $fct

# ----- marts/mart_resultado_geral_br.sql -----
$m1 = @'
select
  nr_turno,
  nr_votavel,
  nm_votavel,
  sum(qt_votos) as qt_votos
from {{ ref('fct_eleicao') }}
where ds_cargo ilike 'PRESIDENTE%'
group by 1,2,3
'@
W "tse\dbt\models\marts\mart_resultado_geral_br.sql" $m1

# ----- marts/mart_resultado_por_estado.sql -----
$m2 = @'
select
  nr_turno,
  ds_cargo,
  sg_uf,
  nr_votavel,
  nm_votavel,
  sum(qt_votos) as qt_votos
from {{ ref('fct_eleicao') }}
where ds_cargo ilike 'PRESIDENTE%' or ds_cargo ilike 'GOVERNADOR%'
group by 1,2,3,4,5
'@
W "tse\dbt\models\marts\mart_resultado_por_estado.sql" $m2

# ----- marts/mart_resultado_por_municipio.sql -----
$m3 = @'
select
  nr_turno,
  ds_cargo,
  sg_uf,
  nm_municipio,
  nr_votavel,
  nm_votavel,
  sum(qt_votos) as qt_votos
from {{ ref('fct_eleicao') }}
group by 1,2,3,4,5,6
'@
W "tse\dbt\models\marts\mart_resultado_por_municipio.sql" $m3

# ----- models/schema.yml -----
$schemaYml = @'
version: 2
models:
  - name: stg_bu_votes
    columns:
      - name: nr_turno
        tests:
          - not_null
          - accepted_values:
              values: [1,2]
      - name: sg_uf
        tests: [not_null]
      - name: nm_municipio
        tests: [not_null]
      - name: ds_cargo_pergunta
        tests: [not_null]
      - name: nr_votavel
        tests: [not_null]
      - name: nm_votavel
        tests: [not_null]
      - name: qt_votos
        tests: [not_null]
  - name: fct_eleicao
  - name: mart_resultado_geral_br
  - name: mart_resultado_por_estado
  - name: mart_resultado_por_municipio
'@
W "tse\dbt\models\schema.yml" $schemaYml

# ----- DAG (garantia) -----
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
W "tse\airflow\dags\tse_bu_2022_pipeline.py" $dag

Write-Host "dbt + DAG criados/atualizados com sucesso."
