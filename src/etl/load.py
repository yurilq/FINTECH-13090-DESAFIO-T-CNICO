import sqlite3
from pathlib import Path
import pandas as pd

def to_sqlite(df: pd.DataFrame, db_path: str, table_name: str = "orders") -> None:
    Path(db_path).parent.mkdir(parents=True, exist_ok=True)
    with sqlite3.connect(db_path) as conn:
        df.to_sql(table_name, conn, if_exists="replace", index=False)
