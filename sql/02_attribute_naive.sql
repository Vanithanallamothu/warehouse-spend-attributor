-- 02_attribute_naive.sql
-- Naive attribution: cost per query = execution_time_hours * warehouse_credit_rate.
-- This is what "attribute spend to teams by summing per-query credits" produces,
-- and it is the method most FinOps dashboards ship on by default because it is
-- the intuitive read of QUERY_HISTORY.
--
-- The problem: warehouse compute is billed by wall clock, not by summed query
-- time. When queries overlap, the warehouse bills for the union of their run
-- windows plus auto-suspend idle padding. Summing per-query credits therefore
-- misses (a) the idle padding, and (b) any hour where the warehouse ran but no
-- queries were attributable (rare, but real).
--
-- The reconciliation step (04_reconcile.sql) surfaces that gap.

drop table if exists attribution_naive;
create table attribution_naive as
select
    q.query_id,
    q.user_name,
    u.team,
    q.warehouse_name,
    q.warehouse_size,
    q.execution_time_ms,
    cast(q.execution_time_ms / 3600000.0 * w.credits_per_hour
         + q.credits_used_cloud_services
     as decimal(18,6)) as attributed_credits
from query_history q
join users      u on u.user_name      = q.user_name
join warehouses w on w.warehouse_name = q.warehouse_name;

-- Naive team-level rollup: what a QUERY_HISTORY-only FinOps report would show.
drop table if exists team_spend_naive;
create table team_spend_naive as
select
    team,
    count(*) as query_count,
    cast(sum(attributed_credits) as decimal(18,4)) as attributed_credits,
    cast(sum(attributed_credits) * 2.50 as decimal(18,2)) as attributed_usd
from attribution_naive
group by team
order by attributed_credits desc;
