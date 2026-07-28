.PHONY: run test report clean all

DB := spend.duckdb

all: run test

run:
	@echo "== generating snowflake-shaped source data =="
	@duckdb $(DB) < sql/01_generate.sql
	@echo "== naive per-query attribution =="
	@duckdb $(DB) < sql/02_attribute_naive.sql
	@echo "== fair-share reconciliation =="
	@duckdb $(DB) < sql/03_attribute_fair_share.sql
	@echo "== per-team reconciliation report =="
	@duckdb $(DB) < sql/04_reconcile.sql
	@echo "== offender detection =="
	@duckdb $(DB) < sql/05_offenders.sql
	@$(MAKE) --no-print-directory report

report:
	@echo ""
	@echo "== EXECUTIVE ONE-LINER =="
	@duckdb $(DB) -c "SELECT naive_total_credits, fair_total_credits, billed_total_credits, hidden_from_naive_usd, pct_of_bill_naive_missed FROM reconciliation_totals;"
	@echo ""
	@echo "== TEAM RECONCILIATION =="
	@duckdb $(DB) -c "SELECT team, naive_credits, fair_credits, hidden_from_naive_usd, pct_hidden FROM reconciliation_report;"
	@echo ""
	@echo "== TOP 5 QUERY OFFENDERS =="
	@duckdb $(DB) -c "SELECT user_name, team, warehouse_name, execution_time_ms, gb_scanned, attributed_usd FROM top_query_offenders LIMIT 5;"
	@echo ""
	@echo "== WAREHOUSE UTILIZATION =="
	@duckdb $(DB) -c "SELECT warehouse_name, warehouse_size, utilization_pct, billed_usd, idle_padding_usd FROM warehouse_utilization;"

test:
	@echo "== assertions =="
	@duckdb -bail $(DB) < tests/assertions.sql
	@echo "all assertions passed"

clean:
	@rm -f $(DB)
