-- 05_offenders.sql
-- FinOps action items. Three views:
--   top_query_offenders     the 10 most expensive individual queries
--   inefficient_queries     queries with the worst credits-per-TB-scanned ratio
--   warehouse_utilization   billed compute vs actual active seconds per warehouse

drop table if exists top_query_offenders;
create table top_query_offenders as
select
    query_id,
    user_name,
    team,
    warehouse_name,
    warehouse_size,
    execution_time_ms,
    round(bytes_scanned / 1024.0 / 1024.0 / 1024.0, 2) as gb_scanned,
    attributed_credits,
    cast(attributed_credits * 2.50 as decimal(18,4)) as attributed_usd
from attribution_fair
order by attributed_credits desc
limit 10;

-- Inefficient queries: high credits per gigabyte scanned. This catches queries
-- that run on oversized warehouses relative to the work they do, or that spin
-- CPU without touching much data.
drop table if exists inefficient_queries;
create table inefficient_queries as
select
    query_id,
    user_name,
    team,
    warehouse_name,
    warehouse_size,
    execution_time_ms,
    round(bytes_scanned / 1024.0 / 1024.0 / 1024.0, 3) as gb_scanned,
    attributed_credits,
    round(attributed_credits / nullif(bytes_scanned / 1024.0 / 1024.0 / 1024.0, 0), 4) as credits_per_gb
from attribution_fair
where bytes_scanned > 100 * 1024 * 1024  -- at least 100MB scanned
order by credits_per_gb desc
limit 10;

drop table if exists warehouse_utilization;
create table warehouse_utilization as
with active as (
    select warehouse_name, sum(execution_time_ms) / 1000.0 as active_seconds
    from query_history
    group by warehouse_name
),
billed as (
    select wmh.warehouse_name, sum(wmh.credits_used_compute) as billed_credits,
           sum(wmh.credits_used_compute) * 3600.0 / max(cph.credits_per_hour) as billed_seconds
    from warehouse_metering_history wmh
    join warehouses cph on cph.warehouse_name = wmh.warehouse_name
    group by wmh.warehouse_name
)
select
    b.warehouse_name,
    w.warehouse_size,
    round(a.active_seconds, 0) as active_seconds,
    round(b.billed_seconds, 0) as billed_seconds,
    round(100.0 * a.active_seconds / b.billed_seconds, 2) as utilization_pct,
    round(b.billed_credits, 2) as billed_credits,
    round((b.billed_credits * 2.50), 2) as billed_usd,
    round((b.billed_credits - a.active_seconds / 3600.0 * w.credits_per_hour) * 2.50, 2) as idle_padding_usd
from billed b
join active a on a.warehouse_name = b.warehouse_name
join warehouses w on w.warehouse_name = b.warehouse_name
order by billed_credits desc;
