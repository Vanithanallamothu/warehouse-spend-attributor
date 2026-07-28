-- 04_reconcile.sql
-- The finance-facing artifact: per-team naive attribution vs fair-share
-- attribution vs the billed truth. The "hidden_from_naive" column is the
-- number a FinOps lead needs to see because it is real money the
-- QUERY_HISTORY dashboard was silently under-reporting.

drop table if exists reconciliation_report;
create table reconciliation_report as
with n as (
    select team, attributed_credits as naive_credits, attributed_usd as naive_usd
    from team_spend_naive
),
f as (
    select team, attributed_credits as fair_credits, attributed_usd as fair_usd
    from team_spend_fair
),
combined as (
    select
        f.team,
        n.naive_credits,
        f.fair_credits,
        cast(f.fair_credits - n.naive_credits as decimal(18,4)) as hidden_from_naive_credits,
        cast((f.fair_credits - n.naive_credits) * 2.50 as decimal(18,2)) as hidden_from_naive_usd,
        f.fair_usd as billed_share_usd
    from f
    join n using (team)
)
select
    team,
    naive_credits,
    fair_credits,
    hidden_from_naive_credits,
    hidden_from_naive_usd,
    billed_share_usd,
    cast(100.0 * (fair_credits - naive_credits) / fair_credits as decimal(9,2)) as pct_hidden
from combined
order by fair_credits desc;

-- Also a grand-total row for the executive one-liner.
drop table if exists reconciliation_totals;
create table reconciliation_totals as
select
    cast((select sum(attributed_credits) from team_spend_naive) as decimal(18,4)) as naive_total_credits,
    cast((select sum(attributed_credits) from team_spend_fair)  as decimal(18,4)) as fair_total_credits,
    cast((select sum(credits_used_compute) from warehouse_metering_history)
         + (select sum(credits_used_cloud_services) from query_history)
         as decimal(18,4)) as billed_total_credits,
    cast(((select sum(attributed_credits) from team_spend_fair)
         - (select sum(attributed_credits) from team_spend_naive)) * 2.50
         as decimal(18,2)) as hidden_from_naive_usd,
    cast(100.0 * ((select sum(attributed_credits) from team_spend_fair)
         - (select sum(attributed_credits) from team_spend_naive))
         / (select sum(attributed_credits) from team_spend_fair)
         as decimal(9,2)) as pct_of_bill_naive_missed;
