import argparse
from .extract import read_csv
from .transform import normalize_orders
from .load import to_sqlite
from .query import get_metrics
from ..utils.logging_conf import get_logger

logger = get_logger("pipeline")

def run(input_path: str, db_path: str) -> dict:
    logger.info("read: %s", input_path)
    df = read_csv(input_path)
    logger.info("transform")
    tdf = normalize_orders(df)
    logger.info("load: %s", db_path)
    to_sqlite(tdf, db_path)
    logger.info("query metrics")
    return get_metrics(db_path)

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", required=True)
    parser.add_argument("--db", default="data/warehouse.db")
    args = parser.parse_args()
    metrics = run(args.input, args.db)
    print(metrics)
