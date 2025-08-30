import json
from datetime import datetime
from airflow import DAG
from airflow.models import Variable
from airflow.operators.empty import EmptyOperator
from airflow.providers.http.operators.http import SimpleHttpOperator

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

    dbt_run = SimpleHttpOperator(
        task_id="dbt_run",
        http_conn_id="dbt_runner",
        endpoint="/run",
        method="POST",
        data=json.dumps({}),
        headers={"Content-Type": "application/json"},
        log_response=True,
    )

    dbt_test = SimpleHttpOperator(
        task_id="dbt_test",
        http_conn_id="dbt_runner",
        endpoint="/test",
        method="POST",
        data=json.dumps({}),
        headers={"Content-Type": "application/json"},
        log_response=True,
    )

    end = EmptyOperator(task_id="end")

    start >> ingest >> load >> dbt_run >> dbt_test >> end
