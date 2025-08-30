# BU 2022 Pipeline (adaptação neste repositório)

## Rodar
```bash
docker compose up --build
```
Acesse:
- Airflow: http://localhost:8080 (admin/admin)
- MinIO: http://localhost:9001 (minio/minio123)
- Transform (debug): http://localhost:8081/health

### Modo rápido (sem internet)
No Airflow → Admin → Variables:
- `USE_LOCAL` = `1`
- `LOCAL_GLOB` = `/data/*.csv` (default)
- `MINIO_BUCKET` = `raw-data`
- `MINIO_PREFIX` = `raw`
Depois **Trigger** a DAG `tse_bu_2022_pipeline`.

### Modo oficial (links BU 2022)
- `USE_LOCAL` = `0`
- `BWEB_URLS` = cole os `.zip` do BU 2022 (separados por vírgula)
Trigger a DAG. As tabelas sairão em:
- staging: `staging.bu_2022`
- analytics: `analytics.fct_eleicao` e `analytics.mart_*`
