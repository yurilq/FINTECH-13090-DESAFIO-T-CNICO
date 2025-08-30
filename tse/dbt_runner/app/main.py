import os, subprocess
from fastapi import FastAPI

app = FastAPI(title="dbt-runner", version="1.0.0")

DBT_DIR = "/opt/dbt"
ENV = dict(os.environ)

def run_cmd(cmd, cwd=DBT_DIR):
    p = subprocess.Popen(cmd, cwd=cwd, env=ENV, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    out = []
    for line in p.stdout:
        out.append(line.rstrip())
    p.wait()
    return p.returncode, "\n".join(out[-400:])

@app.get("/health")
def health():
    return {"status":"ok"}

@app.post("/run")
def dbt_run():
    code, log = run_cmd(["dbt","run","--profiles-dir", DBT_DIR, "--target","prod"])
    return {"ok": code==0, "exit_code": code, "log_tail": log}

@app.post("/test")
def dbt_test():
    code, log = run_cmd(["dbt","test","--profiles-dir", DBT_DIR, "--target","prod"])
    return {"ok": code==0, "exit_code": code, "log_tail": log}
