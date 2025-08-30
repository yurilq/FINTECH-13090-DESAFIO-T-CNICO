#!/usr/bin/env bash
set -euo pipefail

airflow connections delete postgres_default || true
airflow connections add postgres_default   --conn-uri "postgresql+psycopg2://${POSTGRES_USER}:${POSTGRES_PASSWORD}@postgres:5432/${POSTGRES_DB}"

airflow connections delete transform_api || true
airflow connections add transform_api --conn-type http --conn-host "http://transform:8080"

airflow connections delete dbt_runner || true
airflow connections add dbt_runner --conn-type http --conn-host "http://dbt-runner:8082"

airflow variables set USE_LOCAL "1"
airflow variables set LOCAL_GLOB "/data/*.csv"
airflow variables set BWEB_URLS ""
airflow variables set MINIO_BUCKET "${MINIO_BUCKET}"
airflow variables set MINIO_PREFIX "raw"
