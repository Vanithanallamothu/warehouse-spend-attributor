-- 01_generate.sql
-- Synthesize Snowflake-shaped source tables. Column names and types mirror
-- ACCOUNT_USAGE.QUERY_HISTORY and ACCOUNT_USAGE.WAREHOUSE_METERING_HISTORY so
-- the same SQL (with minor dialect swaps) runs on real Snowflake.
--
-- Tables:
--   users                    user -> team mapping
--   warehouses               warehouse -> size and per-hour credit rate
--   query_history            one row per query (subset of the real columns)
--   warehouse_metering_history hourly per-warehouse compute credits billed

drop table if exists users;
drop table if exists warehouses;
drop table if exists query_history;
drop table if exists warehouse_metering_history;

create table users (
    user_name varchar primary key,
    team      varchar
);

insert into users values
    ('alice',   'Analytics'), ('bob',     'Analytics'),  ('carol', 'Analytics'),
    ('dan',     'Data-Eng'),  ('eve',     'Data-Eng'),
    ('frank',   'ML'),        ('grace',   'ML'),         ('helen', 'ML'),
    ('ivan',    'Finance'),   ('julia',   'Finance'),
    ('kevin',   'Ops'),       ('laura',   'Ops'),        ('mia',   'Ops'),
    ('sched',   'Data-Eng');  -- shared scheduler user

-- Snowflake credit rates per warehouse size (list price):
--   XSMALL 1, SMALL 2, MEDIUM 4, LARGE 8, XLARGE 16 credits/hour.
create table warehouses (
    warehouse_name    varchar primary key,
    warehouse_size    varchar,
    credits_per_hour  decimal(6,2),
    auto_suspend_sec  int
);

insert into warehouses values
    ('WH_ANALYTICS', 'MEDIUM', 4.00,  60),
    ('WH_ETL',       'LARGE',  8.00,  60),
    ('WH_ML',        'XLARGE', 16.00, 120);  -- longer auto-suspend for iterative ML work

-- QUERY_HISTORY: 720 queries across 24 hours (one day) on 3 warehouses.
-- Deterministic: query_ordinal drives user, warehouse, start offset, and
-- execution time. No random().
create table query_history as
with q as (
    select i as query_ordinal from generate_series(1, 720) g(i)
),
u as (
    select user_name, row_number() over (order by user_name) - 1 as u_idx from users
),
mapped as (
    select
        q.query_ordinal,
        -- rotate across users and warehouses so distribution has structure.
        -- Multiplier 11 is coprime with 14 (user count) so every user is hit.
        (q.query_ordinal * 11) % (select count(*) from users)  as u_idx,
        case (q.query_ordinal % 6)
            when 0 then 'WH_ANALYTICS' when 1 then 'WH_ANALYTICS' when 2 then 'WH_ANALYTICS'
            when 3 then 'WH_ETL'       when 4 then 'WH_ML'        else       'WH_ETL'
        end as warehouse_name,
        -- queries spread across 24 hours; execution time varies by warehouse
        cast((q.query_ordinal * 137) % 1440 as int) as minute_of_day
    from q
),
enriched as (
    select
        m.query_ordinal,
        printf('01a2b3c4-%016x', m.query_ordinal)::varchar as query_id,
        u.user_name,
        m.warehouse_name,
        (timestamp '2025-11-01 00:00:00' + m.minute_of_day * interval '1' minute
            + ((m.query_ordinal * 13) % 60) * interval '1' second) as start_time,
        m.query_ordinal
    from mapped m
    join u on u.u_idx = m.u_idx
),
sized as (
    select
        e.*,
        w.warehouse_size,
        w.credits_per_hour,
        -- execution time depends on warehouse (bigger = faster for some, but ML long) and query size
        case
            when e.warehouse_name = 'WH_ML'  then 20000 + (e.query_ordinal * 313) % 240000  -- 20s-4min
            when e.warehouse_name = 'WH_ETL' then 5000  + (e.query_ordinal * 191) % 120000  -- 5s-2min
            else                                 500   + (e.query_ordinal * 71)  % 30000    -- 0.5s-30s
        end as execution_time_ms
    from enriched e
    join warehouses w on w.warehouse_name = e.warehouse_name
)
select
    query_id,
    user_name,
    warehouse_name,
    warehouse_size,
    start_time,
    (start_time + execution_time_ms * interval '1' millisecond)::timestamp as end_time,
    cast(execution_time_ms as bigint) as execution_time_ms,
    -- bytes scanned scales with runtime but noisier
    cast((execution_time_ms * 1000000 + ((query_ordinal * 419) % 500000000)) as bigint) as bytes_scanned,
    cast((execution_time_ms / 100 + ((query_ordinal * 53) % 1000)) as bigint) as rows_produced,
    -- Snowflake's own per-query cloud-services credit line (small)
    cast(execution_time_ms / 3600000.0 * 0.05 as decimal(18,8)) as credits_used_cloud_services
from sized;

-- WAREHOUSE_METERING_HISTORY: hourly per-warehouse compute credits.
-- Snowflake bills by warehouse-second, rounded up. Idle-with-autosuspend-delay
-- burns credits without any query being attributable to them, so the sum of
-- per-query execution time is LESS than the billed warehouse-hours. This is
-- the whole point of the reconciliation.
create table warehouse_metering_history as
with hours as (
    select
        w.warehouse_name,
        w.credits_per_hour,
        (timestamp '2025-11-01 00:00:00' + h * interval '1' hour)::timestamp as start_time
    from warehouses w
    cross join generate_series(0, 23) g(h)
),
active as (
    select
        warehouse_name,
        date_trunc('hour', start_time) as hour_start,
        -- active seconds in this hour, capped at 3600
        least(3600, sum(execution_time_ms) / 1000.0) as active_seconds
    from query_history
    group by warehouse_name, date_trunc('hour', start_time)
),
combined as (
    select
        h.warehouse_name,
        h.start_time,
        h.credits_per_hour,
        coalesce(a.active_seconds, 0) as active_seconds
    from hours h
    left join active a on a.warehouse_name = h.warehouse_name and a.hour_start = h.start_time
)
select
    warehouse_name,
    start_time,
    (start_time + interval '1' hour)::timestamp as end_time,
    -- Billed seconds = active seconds + auto-suspend idle padding when the
    -- warehouse ran anything at all in this hour. The padding is why the sum
    -- of query-time credits does NOT equal the billed compute credits.
    cast(
        case
            when active_seconds > 0
                then least(3600, active_seconds + 180)   -- 3 minutes idle padding per active hour
                     * credits_per_hour / 3600.0
            else 0
        end
    as decimal(18,6)) as credits_used_compute
from combined;
