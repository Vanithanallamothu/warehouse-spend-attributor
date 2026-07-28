# ADR-0002: Fair-share allocation of billed warehouse credits, not per-query summation

## Status
Accepted.

## Context
Attributing Snowflake spend to teams starts from `QUERY_HISTORY` because that
is where users and warehouses live. The natural first cut is:
`credits_per_query = execution_time_hours * warehouse_credits_per_hour`,
summed by user and rolled up to teams. This method is what most FinOps
dashboards ship on by default, and it is wrong in a specific way that
matters.

## The problem this decision addresses
Warehouse compute is billed by wall clock, not by summed query time.
`WAREHOUSE_METERING_HISTORY.CREDITS_USED_COMPUTE` charges every second the
warehouse is running, including the auto-suspend delay after the last query
finished. On the demo dataset this padding is $72 (21%) of the total bill;
naive per-query summation reports 108.08 credits attributable while the bill
is 136.88, and no user can be pointed at as the owner of the 28.30-credit gap.

## Options considered
1. **Ignore the gap.** Report the naive number and let finance close the
   variance in a spreadsheet. This is what most first-pass FinOps efforts do,
   and it stops working as soon as anyone asks "which team owes the gap?"
2. **Attribute the gap flat across all teams.** Simple but wrong, because a
   team that never used a warehouse should not pay for its idle padding.
3. **Fair-share by hour and warehouse (chosen).** For each warehouse-hour,
   allocate that hour's billed compute credits to the queries that ran in it,
   proportional to their share of active milliseconds. Queries crossing hour
   boundaries split proportionally between hours. Idle padding is therefore
   distributed across the same queries that were already there, which
   naturally attributes it to the teams that kept the warehouse warm.

## Decision
Reconcile per warehouse-hour and allocate each hour's billed compute credits
to the queries that ran in it, weighted by their active milliseconds inside
that hour. Every credit on the bill ties to a team.

## Consequences
Positive: the fair-share total matches billed compute + cloud services
exactly (residual 0.0000 on the demo, gated by `assert_ties_to_bill`). Teams
see both their naive number and their true share, so the reconciliation
becomes the artifact for a policy conversation about auto-suspend settings
and warehouse right-sizing. Trade-off to state plainly: fair-share attributes
idle padding to whoever ran the last query before the auto-suspend fires, not
to whoever chose the auto-suspend policy. That is defensible (they kept the
warehouse warm) but not the only reasonable choice. A stricter variant would
carve idle padding into its own line and bill it to platform ops. Reasonable
future work.
