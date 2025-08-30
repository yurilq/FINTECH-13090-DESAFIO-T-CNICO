.PHONY: setup test run api fmt lint

setup:
	python -m venv .venv && . .venv/bin/activate && pip install -r requirements.txt

test:
	pytest -q

run:
	python -m src.etl.pipeline --input data/raw/sample_orders.csv --db data/warehouse.db

api:
	uvicorn src.api.main:app --reload --port 8000

fmt:
	python -m pip install black && black src tests

lint:
	python -m pip install flake8 && flake8 src tests
