from fastapi import FastAPI, Body
from pydantic import BaseModel
from ..etl.pipeline import run
from ..etl.query import get_metrics

DB_DEFAULT = "data/warehouse.db"
INPUT_DEFAULT = "data/raw/sample_orders.csv"

app = FastAPI(title="Orders API", version="1.0.0")

class IngestRequest(BaseModel):
    input_path: str | None = None
    db_path: str | None = None

@app.get("/health")
def health():
    return {"status": "ok"}

@app.post("/ingest")
def ingest(payload: IngestRequest = Body(default=None)):
    input_path = payload.input_path if payload and payload.input_path else INPUT_DEFAULT
    db_path = payload.db_path if payload and payload.db_path else DB_DEFAULT
    metrics = run(input_path, db_path)
    return {"message": "ingest done", "metrics": metrics}

@app.get("/orders/metrics")
def metrics(db_path: str = DB_DEFAULT):
    return get_metrics(db_path)
