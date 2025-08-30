import pandas as pd
from src.etl.transform import normalize_orders

def test_normalize_orders_basic():
    df = pd.DataFrame({
        "order_id":[1,2],
        "date":["2025-08-01","2025-08-02"],
        "customer":["A","B"],
        "qty":[2,3],
        "unit_price":[10.0, 20.0],
        "country":["br","AR"]
    })
    out = normalize_orders(df)
    assert list(out.columns) == ["order_id","date","customer","qty","unit_price","total","country"]
    assert out["total"].tolist() == [20.0, 60.0]
    assert out["country"].tolist() == ["BR","AR"]
