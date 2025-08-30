import pandas as pd
from dateutil import parser

def normalize_orders(df: pd.DataFrame) -> pd.DataFrame:
    df = df.rename(columns={c: c.strip().lower() for c in df.columns})
    df["order_id"] = df["order_id"].astype(int)
    df["qty"] = df["qty"].astype(int)
    df["unit_price"] = df["unit_price"].astype(float)
    df["date"] = df["date"].apply(lambda x: parser.parse(str(x)).date())
    df["total"] = df["qty"] * df["unit_price"]
    df["country"] = df["country"].str.upper().str.strip()
    return df[["order_id","date","customer","qty","unit_price","total","country"]]
