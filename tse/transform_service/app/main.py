import os, io, glob, tempfile, zipfile, pathlib, csv
from io import StringIO
from typing import List, Optional
from fastapi import FastAPI, Body
from pydantic import BaseModel
import requests
from minio import Minio
import pandas as pd
from sqlalchemy import create_engine, text

# --------- Config ---------
MINIO_ENDPOINT = os.environ.get("MINIO_ENDPOINT", "minio")
MINIO_PORT = int(os.environ.get("MINIO_PORT", "9000"))
MINIO_SECURE = os.environ.get("MINIO_SECURE", "false").lower() == "true"
MINIO_ACCESS = os.environ.get("MINIO_ROOT_USER", "minio")
MINIO_SECRET = os.environ.get("MINIO_ROOT_PASSWORD", "minio123")
MINIO_BUCKET = os.environ.get("MINIO_BUCKET", "raw-data")

PG_HOST = os.environ.get("PG_HOST", "postgres")
PG_PORT = int(os.environ.get("PG_PORT", "5432"))
PG_USER = os.environ.get("PG_USER", "analytics")
PG_PASSWORD = os.environ.get("PG_PASSWORD", "analytics")
PG_DATABASE = os.environ.get("PG_DATABASE", "warehouse")

CSV_SEP = ";"
CSV_ENCODING = "latin1"

# --------- Helpers ---------
def minio_client():
    return Minio(
        f"{MINIO_ENDPOINT}:{MINIO_PORT}",
        access_key=MINIO_ACCESS,
        secret_key=MINIO_SECRET,
        secure=MINIO_SECURE,
    )

def pg_engine():
    uri = f"postgresql+psycopg2://{PG_USER}:{PG_PASSWORD}@{PG_HOST}:{PG_PORT}/{PG_DATABASE}"
    return create_engine(uri, pool_pre_ping=True)

# --------- API ---------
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
    table: str = "staging.bu_2022"  # ainda não usado nos SQLs abaixo
    chunk_size: int = 100000

@app.get("/health")
def health():
    return {"status": "ok"}

@app.post("/ingest")
def ingest(payload: IngestRequest = Body(...)):
    cli = minio_client()
    if not cli.bucket_exists(MINIO_BUCKET):
        cli.make_bucket(MINIO_BUCKET)
    uploaded = []
    for url in payload.urls or []:
        r = requests.get(url, stream=True, timeout=180)
        r.raise_for_status()
        fname = url.split("/")[-1]
        with tempfile.NamedTemporaryFile(suffix=fname, delete=True) as tmp:
            for chunk in r.iter_content(chunk_size=1024 * 1024):
                if chunk:
                    tmp.write(chunk)
            tmp.flush()
            if fname.lower().endswith(".zip"):
                with zipfile.ZipFile(tmp.name, "r") as zf:
                    for member in zf.namelist():
                        if not member.lower().endswith(".csv"):
                            continue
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
    if not cli.bucket_exists(MINIO_BUCKET):
        cli.make_bucket(MINIO_BUCKET)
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
    if not csv_objs:
        return {"loaded": 0, "message": "No CSVs found"}

    # prepara schemas e tabela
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
        try:
            for chunk in pd.read_csv(
                resp, sep=CSV_SEP, encoding=CSV_ENCODING, chunksize=payload.chunk_size, dtype=str
            ):
                cols = {
                    "NR_TURNO": "nr_turno",
                    "SG_UF": "sg_uf",
                    "NM_MUNICIPIO": "nm_municipio",
                    "DS_CARGO_PERGUNTA": "ds_cargo_pergunta",
                    "NR_VOTAVEL": "nr_votavel",
                    "NM_VOTAVEL": "nm_votavel",
                    "QT_VOTOS": "qt_votos",
                }
                chunk.columns = [c.strip().upper() for c in chunk.columns]
                keep = {src: dst for src, dst in cols.items() if src in chunk.columns}
                if not keep:
                    continue
                tdf = chunk[list(keep.keys())].rename(columns=keep)
                if "qt_votos" in tdf.columns:
                    tdf["qt_votos"] = pd.to_numeric(tdf["qt_votos"], errors="coerce").fillna(0).astype(int)
                if "nr_turno" in tdf.columns:
                    tdf["nr_turno"] = pd.to_numeric(tdf["nr_turno"], errors="coerce").fillna(0).astype(int)

                buf = StringIO()
                writer = csv.writer(buf, delimiter=";", lineterminator="\n", quoting=csv.QUOTE_MINIMAL)
                for row in tdf.itertuples(index=False):
                    writer.writerow(row)
                buf.seek(0)

                # ---- FIX: usar raw_connection com open/close explícitos ----
                raw = engine.raw_connection()
                try:
                    cur = raw.cursor()
                    cur.copy_expert(
                        'COPY "staging"."bu_2022" '
                        '(nr_turno, sg_uf, nm_municipio, ds_cargo_pergunta, nr_votavel, nm_votavel, qt_votos) '
                        "FROM STDIN WITH (FORMAT CSV, DELIMITER ';', HEADER FALSE)",
                        buf,
                    )
                    raw.commit()
                finally:
                    raw.close()
                # -------------------------------------------------------------
                total += len(tdf)
        finally:
            resp.close()
            resp.release_conn()

    return {"table": "staging.bu_2022", "rows_loaded": total}
