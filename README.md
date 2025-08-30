# etl-api-solution — README atualizado

## Visão geral

Pipeline de ingestão e carga (CSV → MinIO → Postgres) orquestrado por Airflow. Componentes:

* **MinIO** (S3 local) — bucket padrão `raw-data`
* **Postgres** (DB `warehouse`)
* **Transform** (FastAPI) — ingere arquivos (via URL ou local) e carrega para Postgres (`staging.bu_2022`)
* **Airflow 2.9.3 (Python 3.11)** — DAG `tse_bu_2022_pipeline`
* **dbt-runner** — executa `dbt run`/`dbt test` contra o DW

Fluxo:

```
CSV local/URL ─┐
               ├──▶ Transform(FastAPI) ──▶ MinIO (raw-data/raw/*.csv)
               │                           │
               │                           ▼
               └───────────── Airflow ───▶ Postgres (warehouse.staging.bu_2022)
                                            ▲
                                            │
                                       dbt-runner
```

---

## Requisitos

* Docker + Docker Compose
* (Windows) PowerShell 5+ ou Windows Terminal
* Portas livres: **5432** (Postgres), **9000/9001** (MinIO), **8081** (Transform), **8082** (dbt-runner)

> **Importante (Airflow):** não instale providers via `_PIP_ADDITIONAL_REQUIREMENTS` no start. Pinar `apache-airflow-providers-http==5.x` força upgrade para **Airflow 3** e pode quebrar o container. A imagem `apache/airflow:2.9.3-python3.11` já traz providers compatíveis (ex.: HTTP 4.x/compat comuns). Se precisar de extras, crie **imagem custom**.

---

## Variáveis de ambiente relevantes

Transform/MinIO (valores padrão usados no código):

* `MINIO_ENDPOINT=minio`
* `MINIO_PORT=9000`
* `MINIO_SECURE=false`
* `MINIO_ROOT_USER=minio`
* `MINIO_ROOT_PASSWORD=minio123`
* `MINIO_BUCKET=raw-data`

Postgres (DW):

* `PG_HOST=postgres`
* `PG_PORT=5432`
* `PG_USER=analytics`
* `PG_PASSWORD=analytics`
* `PG_DATABASE=warehouse`

Airflow → configurar conexão de banco via URI Postgres (ver seção **Conexões do Airflow**).

---

## Levantando os serviços

Suba todos os serviços necessários (ordem sugerida):

```bash
# todos
docker compose up -d postgres minio minio-setup transform dbt-runner airflow-webserver airflow-scheduler

# checar status
docker compose ps
```

MinIO:

* API: [http://localhost:9000](http://localhost:9000)
* Console: [http://localhost:9001](http://localhost:9001) (user: `minio`, pass: `minio123`)

Transform:

* API (host): [http://localhost:8081](http://localhost:8081)

> **Dica:** aguarde o `postgres` ficar **healthy** antes do Airflow iniciar migrations.

---

## Endpoints do Transform (FastAPI)

* `GET /health` → `{ "status": "ok" }`
* `POST /ingest` — baixa de URLs e envia ao MinIO

  ```json
  {
    "urls": ["https://.../arquivo.csv"],
    "prefix": "raw"
  }
  ```
* `POST /ingest_local` — envia do filesystem do container para MinIO

  ```json
  {
    "glob": "/data/*.csv",
    "prefix": "raw"
  }
  ```
* `POST /load` — lê CSVs do MinIO e carrega em Postgres (COPY)

  ```json
  {
    "bucket": "raw-data",
    "prefix": "raw",
    "table": "staging.bu_2022",
    "chunk_size": 50000
  }
  ```

> A API cria os schemas `staging`/`analytics` se não existirem e **trunca** `staging.bu_2022` antes de carregar.

### Exemplos de chamada

**Linux/macOS (curl):**

```bash
curl -s -X POST http://localhost:8081/load \
  -H 'Content-Type: application/json' \
  -d '{"bucket":"raw-data","prefix":"raw","table":"staging.bu_2022","chunk_size":50000}'
```

**Windows/PowerShell (recomendado):**

```powershell
$body = @{ bucket='raw-data'; prefix='raw'; table='staging.bu_2022'; chunk_size=50000 } | ConvertTo-Json -Compress
Invoke-RestMethod -Uri 'http://localhost:8081/load' -Method Post -ContentType 'application/json' -Body $body
```

---

## Conferindo no Postgres

```bash
docker compose exec postgres bash -lc "psql -U analytics -d warehouse -c 'SELECT COUNT(*) FROM staging.bu_2022;'"

docker compose exec postgres bash -lc "psql -U analytics -d warehouse -c 'SELECT * FROM staging.bu_2022 LIMIT 10;'"
```

Tabela criada/esperada:

```sql
CREATE TABLE IF NOT EXISTS staging.bu_2022 (
  nr_turno integer,
  sg_uf text,
  nm_municipio text,
  ds_cargo_pergunta text,
  nr_votavel text,
  nm_votavel text,
  qt_votos integer
);
```

---

## Airflow

### Conferindo a DAG

A DAG `tse_bu_2022_pipeline` deve existir em `/opt/airflow/dags/tse_bu_2022_pipeline.py`.

```bash
docker compose exec airflow-webserver bash -lc "airflow dags list | grep tse_bu_2022_pipeline || true"
```

### Conexões do Airflow

Dentro do container do **webserver**:

```bash
# Postgres do compose (DW)
docker compose exec airflow-webserver bash -lc \
  "airflow connections delete postgres_default || true; \
   airflow connections add postgres_default --conn-uri 'postgresql+psycopg2://analytics:analytics@postgres:5432/warehouse'"

# API transform interna (porta 8080 no cluster docker, 8081 exposta no host)
docker compose exec airflow-webserver bash -lc \
  "airflow connections delete transform_api || true; \
   airflow connections add transform_api --conn-uri 'http://transform:8080'"
```

### Disparar a DAG

```bash
docker compose exec airflow-webserver bash -lc "airflow dags trigger tse_bu_2022_pipeline"
```

### Acompanhar execução

**Linux/macOS (bash):**

```bash
docker compose exec airflow-webserver bash -lc \
  "RID=$(airflow dags list-runs -d tse_bu_2022_pipeline -o plain | awk 'NR==2{print $2}'); \
    echo Run=$RID; \
    airflow tasks states-for-dag-run tse_bu_2022_pipeline $RID"
```

**Windows/PowerShell:**

```powershell
docker --% compose exec airflow-webserver bash -lc "RID=\$(airflow dags list-runs -d tse_bu_2022_pipeline -o plain | awk 'NR==2{print \$2}'); echo Run=\$RID; airflow tasks states-for-dag-run tse_bu_2022_pipeline \$RID"
```

### Logs de task (sem o comando `airflow tasks logs`)

Caminho no container:

```
/opt/airflow/logs/dag_id=<DAG>/run_id=<RUN_ID>/task_id=<TASK>/attempt=1.log
```

Exemplo (bash):

```bash
docker compose exec airflow-webserver bash -lc \
  'RID=$(airflow dags list-runs -d tse_bu_2022_pipeline -o plain | awk "NR==2{print \$2}"); \
   LOGDIR=/opt/airflow/logs/dag_id=tse_bu_2022_pipeline/run_id=$RID/task_id=dbt_run; \
   echo $LOGDIR; ls -lh "$LOGDIR"; tail -n 200 "$LOGDIR"/attempt=*.log'
```

> A task `load_minio_to_postgres_staging` usa `SimpleHttpOperator` (deprecated). Funciona, mas pode ser atualizado futuramente para `HttpOperator`.

---

## dbt-runner

* Serviço exposto em `http://localhost:8082` (se mapeado). A DAG chama este serviço para `dbt run`/`dbt test`.
* Se `dbt_run` falhar, veja logs:

```bash
docker compose logs -f dbt-runner
```

Checklist:

* Profiles apontando para `postgres:5432`, DB `warehouse`, user `analytics`/`analytics`.
* Modelos do dbt disponíveis no volume mapeado do `dbt-runner`.

---

## Dicas & Troubleshooting

### 1) Erro: `error: cannot use sqlite with the LocalExecutor`

Airflow ainda está configurado para SQLite. Garanta que a conexão SQLAlchemy aponte para Postgres e que o serviço `postgres` esteja healthy. Remova qualquer resquício de SQLite.

### 2) Airflow quebra após instalar `apache-airflow-providers-http==5.x`

Isso faz upgrade transitivo para **Airflow 3** dentro do container 2.9.3 e pode resultar em `airflow: command not found`. **Não** use `_PIP_ADDITIONAL_REQUIREMENTS` no start; crie imagem custom se precisar.

### 3) PowerShell + JSON no `curl`

PS trata aspas de forma diferente e pode gerar `422 Unprocessable Entity`. Prefira `Invoke-RestMethod` como mostrado nos exemplos.

### 4) Transform: `TypeError: '_ConnectionFairy' object does not support the context manager protocol`

No SQLAlchemy 2.x, **não** use `with engine.raw_connection()` (não é context manager). Use o padrão:

```python
raw = engine.raw_connection()
try:
    cur = raw.cursor()
    cur.copy_expert('COPY staging.bu_2022 (...) FROM STDIN WITH (FORMAT CSV, DELIMITER \'\;\')', buf)
    raw.commit()
finally:
    raw.close()
```

### 5) MinIO `mc` – Access Denied

Inicialize o alias dentro do container do MinIO e liste:

```bash
docker compose exec minio sh -lc "mc alias set local http://minio:9000 $MINIO_ROOT_USER $MINIO_ROOT_PASSWORD >/dev/null 2>&1 || true; mc ls --recursive local/raw-data | head -n 20"
```

Se o bucket não existir, crie (`mc mb local/raw-data`). Observação: os endpoints do Transform criam o bucket automaticamente quando necessário.

---

## SQL úteis

```sql
-- contagem total
SELECT COUNT(*) FROM staging.bu_2022;

-- amostra
SELECT * FROM staging.bu_2022 LIMIT 10;
```

---

## Comandos rápidos

```bash
# Saúde/Logs
curl http://localhost:8081/health

docker compose logs -f transform
docker compose logs -f airflow-webserver
docker compose logs -f airflow-scheduler

docker compose ps
```

---

## Notas finais

* A UI do Airflow só estará acessível via porta se você mapear no compose. A operação via CLI mostrada acima cobre os casos de desenvolvimento.
* Ajuste `prefix`/`bucket` conforme sua organização no MinIO.
* Mantenha as versões em sincronia (Airflow 2.9.3 + providers compatíveis; Python 3.11 em `transform`).
