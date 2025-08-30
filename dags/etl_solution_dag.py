from datetime import datetime
from airflow import DAG
from airflow.operators.python import PythonOperator

def run_pipeline():
    from src.etl.pipeline import run
    run("data/raw/sample_orders.csv", "data/warehouse.db")

with DAG(
    dag_id="etl_solution_pipeline",
    start_date=datetime(2025, 8, 1),
    schedule="@daily",
    catchup=False,
    tags=["etl"]
):
    PythonOperator(task_id="run_pipeline", python_callable=run_pipeline)
