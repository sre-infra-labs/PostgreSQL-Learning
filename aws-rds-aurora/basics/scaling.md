# PostgreSQL Scaling

Scaling means handling more data, more connections, or more queries than one server can serve well. There are two directions:

- **Vertical scaling (scale up):** give one server more CPU, RAM, storage, or network.
- **Horizontal scaling (scale out):** spread the load across several servers.

Horizontal scaling is further split by workload: **reads** are easy to scale out, **writes** are hard.

---

## 1. Choosing a Strategy

Start from the bottleneck, not from the technology.

```mermaid
flowchart TD
    START["Performance problem"] --> Q1{"Where is the bottleneck?"}
    Q1 -- "Too many connections" --> POOL["Connection pooling<br/>PgBouncer / RDS Proxy"]
    Q1 -- "Read-heavy queries" --> Q2{"Reads need the latest data?"}
    Q2 -- "Yes, always" --> VERT["Scale up primary<br/>or cache at app layer"]
    Q2 -- "Stale data is OK" --> REP["Read replicas<br/>+ load balancing"]
    Q1 -- "Write-heavy workload" --> Q3{"Single table or whole DB too big?"}
    Q3 -- "Table too big / slow maintenance" --> PART["Partitioning<br/>(same server)"]
    Q3 -- "Write volume exceeds one server" --> SHARD["Sharding<br/>(FDW, Citus, Limitless)"]
    Q3 -- "Need writes in several regions" --> MM["Multi-master<br/>(BDR, pgEdge, Bucardo)"]
    Q1 -- "Data size / CPU / RAM" --> VERT2["Vertical scaling"]
```

Work through the cheap options first: query and index tuning, pooling, caching, and vertical scaling. Each horizontal option adds operational complexity that is hard to undo.

---

## 2. Vertical Scaling (Scale Up)

Increase the resources of a single server: CPU cores, RAM, storage size and IOPS, and network bandwidth.

```mermaid
flowchart LR
    S1["Instance<br/>4 vCPU / 16 GB"] -- "resize" --> S2["Instance<br/>16 vCPU / 64 GB"]
    S2 --> NOTE["Resize causes a restart<br/>(brief downtime)<br/>Plan maintenance window"]
```

| Aspect        | Notes                                                                                           |
| ------------- | ----------------------------------------------------------------------------------------------- |
| Effort        | Lowest. No application changes.                                                                 |
| Downtime      | Usually a restart. Use a standby and failover to minimize it.                                   |
| Ceiling       | Largest instance size is finite and cost rises steeply.                                         |
| Single point  | Still one primary for writes. Does not fix write throughput beyond the largest machine.         |
| Tuning needed | Revisit `shared_buffers`, `work_mem`, `max_connections`, `effective_cache_size` after resizing. |

**Rule of thumb:** scale up first. Most workloads run well on one large server with good indexes, pooling, and tuning.

### Storage scaling

- Increase disk size online where the platform allows it (RDS storage autoscaling, Aurora storage grows automatically).
- Check IOPS and throughput, not only capacity. A bigger disk with the same IOPS may not help.
- Keep WAL and data on storage that can sustain peak write rate.

---

## 3. Horizontal Scaling for Reads (Read Replicas)

Streaming replicas (see `ha-replication.md`) serve read-only queries. Adding replicas multiplies read capacity without touching the primary's write path.

```mermaid
flowchart TD
    APP["Application"] --> LB{"Read / write router<br/>HAProxy, pgpool-II,<br/>or app-level routing"}
    LB -- "INSERT / UPDATE / DELETE" --> P[("Primary")]
    LB -- "SELECT" --> R1[("Replica 1")]
    LB -- "SELECT" --> R2[("Replica 2")]
    LB -- "SELECT" --> R3[("Replica 3")]
    P -- "WAL stream" --> R1
    P -- "WAL stream" --> R2
    P -- "WAL stream" --> R3
```

### Load balancing across replicas

- **Application-level routing:** the app keeps separate connection pools for writes and reads. Simple and fast, but the app must understand lag.
- **Proxy-level routing:** HAProxy or pgpool-II sends writes to the primary and reads to replicas, with health checks.
- **Managed endpoints:** RDS and Aurora provide a reader endpoint that spreads connections across replicas.

### Replica lag and consistency

Asynchronous replicas can return stale data. Plan for it:

- Send **read-your-writes** traffic (for example, right after a user updates a profile) to the primary.
- Use `synchronous_commit = remote_apply` for critical reads on a specific standby, at the cost of write latency.
- Monitor `replay_lag` and remove lagging replicas from the read pool.

### Limits

- Each replica re-applies every write, so replicas do not reduce write load on the primary.
- Long queries on a hot standby can conflict with WAL replay. Tune `max_standby_streaming_delay` and `hot_standby_feedback`.
- More replicas mean more WAL senders and replication slots on the primary.

---

## 4. Connection Scaling (Connection Pooling)

PostgreSQL creates one backend process per connection. Thousands of direct connections consume memory and CPU, so pooling often gives the biggest win before any other change.

```mermaid
flowchart LR
    A1["App 1<br/>500 connections"] --> PB["PgBouncer / RDS Proxy<br/>transaction pooling"]
    A2["App 2<br/>500 connections"] --> PB
    A3["App 3<br/>500 connections"] --> PB
    PB -- "40 server connections" --> DB[("PostgreSQL")]
```

| Pooling mode | Server connection released  | Caveats                                                                       |
| ------------ | --------------------------- | ----------------------------------------------------------------------------- |
| Session      | When the client disconnects | Least efficient, safest                                                       |
| Transaction  | At end of each transaction  | Common choice; session state such as `SET` and prepared statements needs care |
| Statement    | After each statement        | Breaks multi-statement transactions; rarely used                              |

---

## 5. Horizontal Scaling for Writes

Writes must be coordinated. There are three families of approach, each with different trade-offs.

| Approach     | What it does                                    | Fixes write throughput? | Complexity |
| ------------ | ----------------------------------------------- | ----------------------- | ---------- |
| Partitioning | Splits one table into pieces on the same server | Partly (see 5.1)        | Low        |
| Sharding     | Splits data across multiple primaries           | Yes                     | High       |
| Multi-master | Several nodes accept writes and sync changes    | Yes, for multi-region   | Very high  |

### 5.1 Partitioning (same server)

Native declarative partitioning splits a large table by range, list, or hash. Partition pruning lets queries skip irrelevant partitions. It helps with very large tables, fast deletes (drop a partition), and maintenance. It still uses one server's CPU, memory, and WAL stream, so it does not raise the write ceiling of that server.

**Throughput gain through tablespaces:** each partition can be placed in its own tablespace, and each tablespace can sit on a separate disk or volume. Queries and writes that touch different partitions then use different I/O paths, so a single logical table can get more aggregate disk bandwidth and IOPS than one volume provides.

```mermaid
flowchart LR
    T["orders (partitioned by month)"] --> P1["orders_2026_01<br/>tablespace: ts_disk1"]
    T --> P2["orders_2026_02<br/>tablespace: ts_disk2"]
    T --> P3["orders_2026_03<br/>tablespace: ts_disk3"]
    P1 --- D1[("Volume 1")]
    P2 --- D2[("Volume 2")]
    P3 --- D3[("Volume 3")]
```

```sql
CREATE TABLESPACE ts_disk2 LOCATION '/mnt/disk2';

CREATE TABLE orders_2026_02 PARTITION OF orders
    FOR VALUES FROM ('2026-02-01') TO ('2026-03-01')
    TABLESPACE ts_disk2;
```

Limits of this approach:

- **Bottlenecks that stay shared:** WAL is written by one stream, and CPU, shared buffers, and the connection limit are shared across all partitions. Writes that land in one partition (for example, the current month) still hit a single disk.
- **Storage platform:** on managed services such as RDS and Aurora you do not choose individual disks, so tablespace-based I/O spreading is mainly for self-managed servers.
- **Partition key choice** decides the spread. If all writes go to the newest partition, the extra tablespaces do not help write throughput.

```mermaid
flowchart TD
    T["orders (partitioned by month)"] --> P1["orders_2026_01"]
    T --> P2["orders_2026_02"]
    T --> P3["orders_2026_03"]
    T --> PD["orders_default"]
    Q["SELECT ... WHERE order_date in March"] -. "pruning: only P3 scanned" .-> P3
```

### 5.2 Sharding (multiple primaries)

Sharding distributes rows across several independent PostgreSQL servers using a shard key, such as `tenant_id` or `customer_id`. Each shard owns a subset of the data and handles its own writes.

```mermaid
flowchart TD
    APP["Application or coordinator"] --> RT{"Shard key<br/>tenant_id % 3"}
    RT -- "0" --> S0[("Shard 0")]
    RT -- "1" --> S1[("Shard 1")]
    RT -- "2" --> S2[("Shard 2")]
```

Ways to implement sharding in PostgreSQL:

- **Foreign Data Wrappers (`postgres_fdw`):** a coordinator table accesses remote partitions as foreign tables. Built in, but you manage routing, rebalancing, and cross-shard queries yourself.
- **Citus:** an extension that turns PostgreSQL into a distributed database with distributed tables, reference tables, and parallel cross-shard queries.
- **Application sharding:** the app picks the database for each request. Full control, but all cross-shard logic lives in the app.
- **Managed options:** Aurora Limitless Database provides horizontal write scaling on Aurora PostgreSQL. Verify current availability and limits in AWS documentation.

Challenges:

- **Cross-shard transactions and joins** are slower and harder to make atomic.
- **Shard key choice** is permanent in practice. A poor key creates hot shards.
- **Rebalancing** data moves rows between shards while the system stays online.
- **Global constraints** such as unique keys across shards need the shard key in the constraint or a central registry.

### 5.3 Multi-master (write to any node)

Multi-master lets two or more nodes accept writes for the same data and replicate changes to each other. The main challenge is **conflicts**: two nodes update the same row at the same time.

```mermaid
sequenceDiagram
    participant A as Node A (Region 1)
    participant B as Node B (Region 2)
    Note over A,B: Both start with row id=7, balance=100
    A->>A: UPDATE balance = 150 (id=7)
    B->>B: UPDATE balance = 80 (id=7)
    A-->>B: Replicate change
    B-->>A: Replicate change
    Note over A,B: Conflict detected.<br/>Resolve: last-write-wins,<br/>custom rule, or reject
```

Challenges:

- **Data integrity:** unique keys, foreign keys, and sequences are hard to enforce across nodes. Use globally unique IDs (UUID, or sequence ranges per node).
- **Data consistency:** nodes are briefly out of sync. Decide which conflicts are acceptable and how they resolve.
- **Schema changes** must be applied to every node in a compatible order.
- **Operational cost:** monitoring, conflict logs, and recovery are more complex than for a primary-standby setup.

#### Multi-master options

| Option              | Type                             | Licence / availability                               | Notes                                                                                                          |
| ------------------- | -------------------------------- | ---------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| BDR (EDB)           | Commercial                       | Commercial, EDB Postgres                             | Mature bi-directional logical replication with conflict handling. Check current licence terms before adopting. |
| pgEdge              | Commercial with open-source core | Commercial support on open-source components (Spock) | Multi-master logical replication, geo-distributed. Verify current licensing.                                   |
| Bucardo             | Open source                      | Open source (Perl)                                   | Trigger-based multi-master replication. Works on older versions; more manual setup.                            |
| Citus / Postgres-XL | Open source                      | Open source                                          | Distributed sharded setups; they scale writes but are not general multi-master.                                |
| pgpool-II           | Open source                      | Open source                                          | Query routing and replication modes; not a full multi-master solution.                                         |

> **Correction to earlier outline:** Bucardo is open source, not commercial. BDR is commercial.

---

## 6. Choosing Between Options

| Need                               | Recommended first step                | Next step if it is not enough                         |
| ---------------------------------- | ------------------------------------- | ----------------------------------------------------- |
| Many client connections            | PgBouncer or RDS Proxy                | Tune app connection pools                             |
| Slow reads, stale data acceptable  | Read replicas with a reader endpoint  | Caching layer (Redis, app cache)                      |
| Slow reads, must be fresh          | Scale up the primary                  | Routing critical reads to primary                     |
| Very large table, slow maintenance | Declarative partitioning              | Archive or move cold partitions                       |
| Write throughput beyond one server | Sharding (Citus or application-level) | Multi-master only if multi-region writes are required |
| Writes in several regions          | Multi-master (BDR, pgEdge, Bucardo)   | Redesign for regional ownership of data               |

---

## 7. AWS RDS and Aurora Context

```mermaid
flowchart TD
    Q{"Scaling need"} --> UP["Scale up<br/>Change instance class"]
    Q --> RR["Read scaling<br/>Read replicas"]
    Q --> CP["Connections<br/>RDS Proxy"]
    Q --> SL["Variable load<br/>Aurora Serverless v2"]
    Q --> XW["Write scaling<br/>Aurora Limitless"]
    RR --> RE["Aurora: up to 15 replicas<br/>RDS PostgreSQL: up to 5 replicas<br/>Verify current limits"]
    UP --> DT["Causes a reboot<br/>Use Multi-AZ to reduce downtime"]
```

- **Scale up:** change the DB instance class. Multi-AZ reduces downtime during the change.
- **Storage:** RDS storage autoscaling grows allocated storage when free space runs low. Aurora storage grows automatically up to its maximum.
- **Read replicas:** RDS and Aurora both support replicas. Aurora replicas share storage with the writer, so replica lag is typically much lower than RDS replica lag.
- **Aurora Serverless v2:** scales compute capacity in small increments automatically. Useful for spiky or unpredictable load.
- **RDS Proxy:** managed connection pooling for RDS and Aurora. Use it for Lambda and high-connection applications.
- **Aurora Global Database:** cross-region read replicas with fast promotion. Not multi-master.
- **Limits:** replica counts, instance sizes, and feature availability change. Confirm them in current AWS documentation.

---

## 8. Common Pitfalls

- Scaling reads without handling replica lag, which causes users to see their own changes disappear.
- Adding replicas to fix a write bottleneck. Replicas do not reduce primary write load.
- Thousands of direct connections instead of a pooler.
- Choosing a sharding key that is not in most queries, so every query hits all shards.
- Partitioning a table without queries that filter on the partition key, so pruning never happens.
- Treating multi-master as a default. It adds conflict handling everywhere. Use it only for real multi-region write needs.

---

## 9. Quick Reference

```sql
-- Find the largest tables (candidates for partitioning or sharding)
SELECT relname, pg_size_pretty(pg_total_relation_size(relid)) AS total_size
FROM pg_catalog.pg_statio_user_tables
ORDER BY pg_total_relation_size(relid) DESC
LIMIT 10;

-- Current connections vs limit (candidates for pooling)
SELECT count(*) AS connections,
       current_setting('max_connections') AS max_connections
FROM pg_stat_activity;

-- Partition pruning check
EXPLAIN SELECT * FROM orders WHERE order_date >= '2026-03-01';
```
