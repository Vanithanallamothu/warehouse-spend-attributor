-- assertions.sql
-- Guard rails. Every check raises an error on failure; run under `duckdb -bail`
-- so a failure aborts and returns exit 1.

-- 1. Fair-share attribution ties to the bill: sum(attributed) = sum(compute) + sum(cloud).
select
    case when abs(
            (select sum(attributed_credits) from attribution_fair)
          - (select sum(credits_used_compute) from warehouse_metering_history)
          - (select sum(credits_used_cloud_services) from query_history)
        ) > 0.01
    then error('fair-share attribution does not tie to billed compute + cloud services')
    else null end;

-- 2. Every query in QUERY_HISTORY is present in attribution_fair (no dropped queries).
select
    case when (select count(*) from attribution_fair) <> (select count(*) from query_history)
    then error('attribution_fair row count does not match query_history')
    else null end;

-- 3. Every team from users appears in team_spend_fair (no lost teams).
select
    case when (select count(distinct team) from team_spend_fair)
           <> (select count(distinct team) from users)
    then error('team_spend_fair is missing at least one team')
    else null end;

-- 4. Naive attribution should be strictly less than the fair-share total on
--    any dataset where idle padding exists. If they match, either the data has
--    no idle time (unlikely in real Snowflake) or the reconciliation is broken.
select
    case when (select sum(attributed_credits) from team_spend_naive)
          >= (select sum(attributed_credits) from team_spend_fair)
    then error('naive attribution should be less than fair-share; reconciliation may be broken')
    else null end;

-- 5. No negative attributed credits anywhere (sign flip catches).
select
    case when exists (select 1 from attribution_fair where attributed_credits < 0)
    then error('attribution_fair contains a negative credit value')
    else null end;

-- 6. Warehouse utilization percentages must be between 0 and 100.
select
    case when exists (select 1 from warehouse_utilization
                      where utilization_pct < 0 or utilization_pct > 100)
    then error('warehouse_utilization percent outside [0, 100]')
    else null end;
