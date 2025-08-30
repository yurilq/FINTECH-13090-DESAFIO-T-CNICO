import sqlite3

def get_metrics(db_path: str):
    with sqlite3.connect(db_path) as conn:
        cur = conn.cursor()
        cur.execute("SELECT SUM(total) FROM orders")
        total_revenue = cur.fetchone()[0] or 0.0
        cur.execute("SELECT date, SUM(total) FROM orders GROUP BY date ORDER BY date")
        by_day = [{"date": r[0], "revenue": r[1]} for r in cur.fetchall()]
        cur.execute("SELECT country, SUM(total) FROM orders GROUP BY country ORDER BY SUM(total) DESC")
        by_country = [{"country": r[0], "revenue": r[1]} for r in cur.fetchall()]
    return {"total_revenue": total_revenue, "by_day": by_day, "by_country": by_country}
