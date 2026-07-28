-- 03_attribute_fair_share.sql
-- Fair-share attribution: for each warehouse-hour, allocate that hour's billed
-- compute credits to the queries that ran in it, proportional to the query's
-- share of active seconds in that hour. Idle-padding credits (the difference
-- between billed and active) get allocated to those same queries by the same
-- share, so every credit on the bill is attributable to a query and therefore
-- a team.
--
-- The rule: if a query ran for X seconds in a warehouse-hour that had Y total
-- active seconds and Z billed seconds, it owns Z * (X / Y) seconds of billed
-- time. Cost per query = billed_seconds * credits_per_hour / 3600 plus the
-- query's own cloud-services credits.
--
-- Queries that straddle an hour boundary contribute to both hours; the split
-- is proportional to the milliseconds inside each hour. That accuracy matters
-- because ETL jobs frequently run for tens of minutes and cross the top of
-- the hour.

drop table if exists query_hour_segments;
create table query_hour_segments as
with hours as (
    select warehouse_name, start_time as hour_start, end_time as hour_end,
           credits_used_compute
    from warehouse_metering_history
),
segments as (
    select
        q.query_id,
        q.user_name,
        q.warehouse_name,
        h.hour_start,
        h.credits_used_compute as hour_billed_credits,
        -- overlap in milliseconds between the query and the hour
        greatest(0, epoch_ms(least(q.end_time, h.hour_end)) - epoch_ms(greatest(q.start_time, h.hour_start))) as overlap_ms
    from query_history q
    join hours h
      on h.warehouse_name = q.warehouse_name
     and q.start_time < h.hour_end
     and q.end_time   > h.hour_start
)
select * from segments where overlap_ms > 0;

drop table if exists attribution_fair;
create table attribution_fair as
with hour_totals as (
    select warehouse_name, hour_start, sum(overlap_ms) as hour_active_ms
    from query_hour_segments
    group by warehouse_name, hour_start
),
per_segment as (
    select
        s.query_id,
        s.user_name,
        s.warehouse_name,
        s.hour_start,
        s.overlap_ms,
        ht.hour_active_ms,
        s.hour_billed_credits,
        -- share of this warehouse-hour's billed credits owned by this segment
        s.hour_billed_credits * (s.overlap_ms::double / ht.hour_active_ms) as segment_credits
    from query_hour_segments s
    join hour_totals ht
      on ht.warehouse_name = s.warehouse_name
     and ht.hour_start     = s.hour_start
),
per_query as (
    select
        query_id,
        user_name,
        warehouse_name,
        sum(segment_credits) as compute_credits
    from per_segment
    group by query_id, user_name, warehouse_name
)
select
    q.query_id,
    q.user_name,
    u.team,
    q.warehouse_name,
    q.warehouse_size,
    q.execution_time_ms,
    q.bytes_scanned,
    cast(coalesce(pq.compute_credits, 0)
         + q.credits_used_cloud_services as decimal(18,6)) as attributed_credits
from query_history q
join users      u  on u.user_name      = q.user_name
left join per_query pq on pq.query_id  = q.query_id;

-- Team rollup under fair-share attribution.
drop table if exists team_spend_fair;
create table team_spend_fair as
select
    team,
    count(*) as query_count,
    cast(sum(attributed_credits) as decimal(18,4)) as attributed_credits,
    cast(sum(attributed_credits) * 2.50 as decimal(18,2)) as attributed_usd
from attribution_fair
group by team
order by attributed_credits desc;
