FROM public.ecr.aws/docker/library/python:3.12-slim

ENV AIRFLOW_HOME=/opt/airflow \
    PIP_NO_CACHE_DIR=1 \
    PATH="/usr/local/bin:$PATH"

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential curl tini && \
    rm -rf /var/lib/apt/lists/*

RUN pip install --upgrade pip && \
    pip install \
      "apache-airflow==2.9.3" \
      "apache-airflow-providers-http>=5.6.0" \
      "dbt-core>=1.7.0" "dbt-postgres>=1.7.0" \
      "psycopg2-binary>=2.9"

WORKDIR /opt/airflow
COPY airflow/dags /opt/airflow/dags
COPY airflow/scripts /opt/airflow/scripts
COPY dbt /opt/airflow/dbt

EXPOSE 8080
