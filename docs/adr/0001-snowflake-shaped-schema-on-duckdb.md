# ADR-0001: Snowflake-shaped schema on DuckDB, not raw Snowflake

## Status
Accepted.

## Context
The problem is a Snowflake FinOps one: attribute the credits Snowflake bills
against `ACCOUNT_USAGE.QUERY_HISTORY` and `WAREHOUSE_METERING_HISTORY` to
teams, and surface the gap between per-query attribution and the actual bill.
Two ways to prototype it: against a real Snowflake account, or against a local
copy of the schema.

## Options considered
1. **Real Snowflake account.** Highest fidelity, but every reviewer would need
   credentials, warehouse credits burn during evaluation, and the reproducibility
   depends on account-specific data. Iteration cost is measured in credits.
2. **Snowflake-shaped tables on DuckDB (chosen).** Same column names, same types
   (VARCHAR, TIMESTAMP, NUMBER), same semantics (billed by wall clock, active
   time plus autosuspend padding). The SQL is portable with minor dialect swaps
   (`epoch_ms` becomes `DATEDIFF('millisecond', ...)`, `interval '1' hour`
   becomes `INTERVAL '1 HOUR'`). Runs in CI with no credentials.
3. **A CSV or Parquet dump from a real account.** Reproducible but frozen in
   time and tied to whoever produced the dump. Also risks including real user
   names and query text.

## Decision
Ship the source schema on DuckDB with column names and types that mirror
`ACCOUNT_USAGE.QUERY_HISTORY` and `WAREHOUSE_METERING_HISTORY`. The generator
is deterministic (no `random()`) so a fresh run reproduces every number, and
the attribution logic is the reusable artifact.

## Consequences
Positive: the whole engine runs on a laptop and in CI with `make run`. The
core reconciliation SQL (03_attribute_fair_share.sql) is portable to real
Snowflake by replacing only the interval and epoch_ms syntax. The generator
produces a realistic distribution (idle padding hidden from naive attribution
is 21% of the bill), which is the phenomenon a real FinOps engagement is
usually trying to explain. Negative: a Snowflake-specific detail like
`CREDITS_USED_CLOUD_SERVICES` being billed only above a 10% adjustment
threshold is simplified here; the model treats cloud-services credits as
per-query line items and does not subtract the 10 percent adjustment. The
attribution logic is unaffected.
