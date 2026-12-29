# PostgreSQL High Availability & Replication

High availability (HA) means keeping a database reachable when a server, disk, zone, or network fails. In PostgreSQL this is usually built from **replication** (copying changes to one or more standby servers) plus **failover** (promoting a standby when the primary is lost).

---

## 1. Core Terminology

| Term                            | Meaning                                                                                               |
| ------------------------------- | ----------------------------------------------------------------------------------------------------- |
| **Primary** (formerly *master*) | The only server that accepts writes. Generates WAL.                                                   |
| **Standby** (formerly *slave*)  | A server that replays WAL from the primary and acts as a recovery target.                             |
| **WAL**                         | Write-Ahead Log. Every change is written here before data files. Replication is built on shipping it. |
| **Replication**                 | The continuous process of keeping standbys in sync with the primary.                                  |
| **Replication lag**             | How far behind a standby is (in time or bytes of WAL).                                                |
| **Failover**                    | Promoting a standby to primary after the primary fails (or on purpose, for maintenance).              |
| **Switchover**                  | A planned, controlled role swap with no data loss.                                                    |

### Architecture at a glance

```mermaid
flowchart LR
    Client["Application"] -- "Read / Write" --> P[("Primary")]
    P -- "WAL stream" --> S1[("Standby 1<br/>Hot: read-only")]
    P -- "WAL stream" --> S2[("Standby 2<br/>Warm: no connections")]
    Client -. "Read-only queries" .-> S1
```

---

## 2. Standby Types: Warm vs Hot

| Aspect                     | Warm Standby         | Hot Standby                                      |
| -------------------------- | -------------------- | ------------------------------------------------ |
| Accepts client connections | No                   | Yes, **read-only**                               |
| WAL replay                 | Continuous           | Continuous                                       |
| Typical use                | Pure failover target | Failover target **and** read scaling / reporting |
| Config                     | `hot_standby = off`  | `hot_standby = on` (default on PG 10+)           |

> **Note:** "Warm standby" is the older term for a standby that replays WAL but cannot serve queries. Since PostgreSQL 9.0, "hot standby" means a standby that also serves read-only queries.

```mermaid
flowchart TD
    W["WAL received from primary"] --> R["Replay WAL on standby"]
    R --> Q{"hot_standby = on?"}
    Q -- "Yes (hot)" --> RO["Read-only queries allowed"]
    Q -- "No (warm)" --> NO["Connections refused until promotion"]
```

---

## 3. Replication Taxonomy

```mermaid
flowchart TD
    REP["PostgreSQL Replication"] --> PHY["Physical (block-level)"]
    REP --> LOG["Logical (row-level)"]
    PHY --> SHIP["Log shipping<br/>(WAL files)"]
    PHY --> STREAM["Streaming<br/>(WAL records)"]
    STREAM --> ASYNC["Asynchronous<br/>(default)"]
    STREAM --> SYNC["Synchronous"]
    STREAM --> CASC["Cascading<br/>(standby feeds standby)"]
    LOG --> PUBSUB["Publication / Subscription"]
```

| Type                 | Unit replicated                   | Granularity     | Same major version required | Readable standby                 |
| -------------------- | --------------------------------- | --------------- | --------------------------- | -------------------------------- |
| Log shipping         | WAL segment files (16 MB default) | Whole cluster   | Yes                         | Only with hot standby            |
| Streaming (physical) | WAL records                       | Whole cluster   | Yes                         | Yes (hot standby)                |
| Logical              | Decoded row changes               | Selected tables | No (cross-version possible) | Yes (it is a normal writable DB) |

---

## 4. Physical Replication (WAL-Based)

Physical replication ships the **exact changes** the primary made to its data files, so the standby becomes a byte-for-byte copy of the cluster. It covers all databases, tables, and indexes in the cluster; you cannot choose a subset.

### 4.1 Log Shipping

WAL is shipped as whole segment files. A standby only sees a segment once it is complete, so lag can be as large as one segment (16 MB) plus the archive delay.

```mermaid
sequenceDiagram
    participant P as Primary
    participant A as Archive (S3 / NFS)
    participant S as Standby
    P->>P: Fill WAL segment (16 MB)
    P->>A: archive_command copies segment
    S->>A: restore_command fetches segment
    S->>S: Replay segment
    Note over P,S: Lag = time to fill a segment + transfer + replay
```

Key settings:

- Primary: `archive_mode = on`, `archive_command = '...'`
- Standby: `restore_command = '...'`, standby mode enabled (`standby.signal` file)
- Optional: `archive_timeout` to force a segment switch on idle systems

### 4.2 Streaming Replication

The standby opens a connection to the primary and receives WAL records continuously, as they are generated. This is far more up to date than log shipping and is the standard approach today.

```mermaid
sequenceDiagram
    participant C as Client
    participant P as Primary
    participant S as Standby
    C->>P: COMMIT
    P->>P: Write WAL to disk
    P-->>S: Stream WAL records
    P-->>C: COMMIT acknowledged (async: immediately)
    S->>S: Write and replay WAL
```

Key settings:

- Primary: `wal_level = replica` (or `logical`), `max_wal_senders`, `max_replication_slots`
- Standby: `primary_conninfo = 'host=... user=replicator ...'`, `hot_standby = on`
- Monitor on primary: `pg_stat_replication` (`write_lag`, `flush_lag`, `replay_lag`)
- Monitor on standby: `pg_stat_wal_receiver`

#### Common reasons for replication delay

- Network slowness or packet loss between sites
- Huge transactions (large bulk loads, big `DELETE`/`UPDATE` batches)
- Misconfiguration (too few `max_wal_senders`, a slow replay, missing replication slot cleanup)
- Disparity in hardware: standby with slower disks or less CPU than primary
- Long-running queries on a hot standby that block WAL replay (conflicts with `max_standby_streaming_delay`)

### 4.3 Asynchronous vs Synchronous Streaming

**Asynchronous** (default): the primary reports `COMMIT` success as soon as its own WAL is flushed. Standbys may lag, so a primary crash can lose the most recent committed transactions (RPO > 0).

**Synchronous**: the primary waits until at least one named standby confirms the WAL before returning success. RPO = 0 for committed data, at the cost of latency.

```mermaid
sequenceDiagram
    participant C as Client
    participant P as Primary
    participant S1 as Sync Standby
    C->>P: COMMIT
    P->>P: Flush WAL locally
    P->>S1: Send WAL
    S1->>S1: Flush WAL
    S1-->>P: Ack (remote_write / on / remote_apply)
    P-->>C: COMMIT success
```

Key settings:

- `synchronous_standby_names = 'FIRST 1 (standby1, standby2)'` (or `ANY 1 (...)`)
- `synchronous_commit` controls how far the ack must go:

| Value           | Waits for                       | Durability on standby | Visibility on standby             |
| --------------- | ------------------------------- | --------------------- | --------------------------------- |
| `remote_write`  | Standby OS has received WAL     | Not yet flushed       | Not yet replayed                  |
| `on`            | Standby has flushed WAL to disk | Yes                   | Not yet replayed                  |
| `remote_apply`  | Standby has replayed WAL        | Yes                   | Yes (read-your-writes on standby) |
| `off` / `local` | Nothing extra                   | Varies                | Varies                            |

> **Trade-off:** If no synchronous standby is available, writes block. Use `ANY n` or multiple candidates for resilience.

### 4.4 Cascading Replication

A standby can itself stream WAL to further standbys. This reduces load on the primary when many replicas exist, and it helps across regions: one relay standby per region fans out to local replicas.

```mermaid
flowchart LR
    P[("Primary<br/>us-east-1")] --> R1[("Relay standby<br/>eu-west-1")]
    R1 --> E1[("Replica A")]
    R1 --> E2[("Replica B")]
```

Set `hot_standby_feedback` and `max_wal_senders` on relays as needed, and ensure cascaded standbys can keep up with the relay, or lag accumulates.

---

## 5. Logical Replication

Logical replication decodes WAL into **row-level change messages** and publishes them for selected tables. It uses a publish-subscribe model and is similar in spirit to SQL Server's transactional replication.

```mermaid
flowchart LR
    subgraph Publisher
        T1[("orders")]
        T2[("customers")]
        PUB["Publication<br/>pub_sales"]
        T1 --> PUB
        T2 --> PUB
    end
    subgraph Subscriber
        SUB["Subscription<br/>sub_reporting"]
        T3[("orders copy")]
        T4[("customers copy")]
        SUB --> T3
        SUB --> T4
    end
    PUB -- "Decoded row changes" --> SUB
```

### Physical vs Logical at a glance

| Aspect               | Physical (streaming) | Logical                                     |
| -------------------- | -------------------- | ------------------------------------------- |
| Scope                | Entire cluster       | Chosen tables / publications                |
| Standby writable     | No                   | Yes (subscriber is a normal database)       |
| Cross-major-version  | No                   | Yes                                         |
| Replicates DDL       | Yes (implicitly)     | No; schema changes must be applied manually |
| Replicates sequences | Yes                  | Not continuously; must refresh values       |
| Overhead             | Low                  | Higher (decoding, per-row apply)            |
| `wal_level` needed   | `replica`            | `logical`                                   |

### Typical use cases

- **Change Data Capture (CDC)** feeding analytics or event pipelines
- **Consolidation** of data from several databases into one reporting database
- **Selective sharing**: expose only a subset of tables or columns to another team
- **Zero/low-downtime major version upgrades**
- **Partial migration** between environments or clouds

### Limitations to plan for

- Tables need a primary key (or a `REPLICA IDENTITY`) to replicate `UPDATE` and `DELETE`.
- Schema changes are not sent automatically; apply them on the subscriber first or in the same order.
- Large transactions take time to decode and apply, which increases lag.

---

## 6. Failover and Switchover

Failover promotes a standby to primary. Promotion ends recovery and opens the server for writes; it creates a new timeline.

```mermaid
flowchart TD
    A["Primary failure detected"] --> B{"Standby caught up enough?"}
    B -- "Yes" --> C["Promote standby<br/>pg_promote() or pg_ctl promote"]
    B -- "No, async lag" --> D["Decide: accept data loss<br/>or wait for lag to clear"]
    D --> C
    C --> E["Repoint apps to new primary<br/>(DNS, VIP, or proxy)"]
    E --> F["Rebuild or rewind old primary<br/>as new standby (pg_rewind)"]
    F --> G["Old primary rejoins as standby"]
```

### Failover vs switchover

|                | Failover                           | Switchover                                |
| --             | ----------                         | ------------                              |
| Trigger        | Unplanned (crash, network loss)    | Planned (maintenance, upgrade)            |
| Data loss risk | Possible with async replication    | None (primary is shut down cleanly first) |
| Old primary    | Often needs `pg_rewind` or rebuild | Becomes standby directly                  |

### Detection and automation

Failover is usually automated by an external tool that watches the primary and manages promotion and endpoint changes:

- **Patroni** (with etcd, Consul, or ZooKeeper as the DCS)
- **repmgr**
- **pg_auto_failover**
- Cloud-managed services (see Section 7)

Avoid **split brain** (two primaries accepting writes). Use a consensus store or fencing so that only one node can be promoted.

---

## 7. AWS RDS and Aurora Context

This folder is about AWS, so here is how the concepts map to managed services. Confirm exact behavior against current AWS documentation before relying on it.

```mermaid
flowchart TD
    Q{"Which AWS option?"} --> RDS["RDS for PostgreSQL<br/>Single-AZ"]
    Q --> MAZ["RDS Multi-AZ instance"]
    Q --> AUR["Aurora PostgreSQL"]
    MAZ --> MAZ1["Synchronous physical replication<br/>to standby in another AZ"]
    MAZ --> MAZ2["Standby not readable<br/>Automatic failover (DNS endpoint)"]
    AUR --> AUR1["Shared distributed storage<br/>6 copies across 3 AZs"]
    AUR --> AUR2["Up to 15 readers<br/>share the same storage"]
    AUR --> AUR3["Failover promotes a reader<br/>typically well under a minute"]
```

- **RDS Multi-AZ** is high availability through a synchronous standby in a different Availability Zone. You do not manage `primary_conninfo` or replication slots yourself. Use the cluster endpoint so applications follow the failover.
- **Aurora** separates compute from storage. Writes go to six storage copies across three AZs and need a quorum; readers attach to the same storage volume, so reader lag is typically very small. Use the **writer endpoint** for writes and the **reader endpoint** for load-balanced reads.
- **Logical replication** is still available on RDS and Aurora PostgreSQL (set `rds.logical_replication = 1` in the parameter group). Use it for CDC or migrations, for example with AWS DMS.

---

## 8. Quick Reference

| Goal                                      | Use                                                                 |
| ----------------------------------------- | ------------------------------------------------------------------- |
| Simple standby, cheap, minimal lag        | Async streaming replication                                         |
| Zero data loss on failover                | Synchronous streaming (`synchronous_commit = on` or `remote_apply`) |
| Read scaling                              | Hot standby (async), or Aurora readers                              |
| Many replicas or multi-region fan-out     | Cascading replication                                               |
| Subset of tables, version upgrade, CDC    | Logical replication                                                 |
| Archive-based recovery, disaster recovery | Log shipping to object storage plus PITR                            |

### Verification queries

```sql
-- On primary: state and lag of each standby
SELECT application_name, state, sync_state,
       write_lag, flush_lag, replay_lag
FROM pg_stat_replication;

-- On standby: is it in recovery, and how far behind is replay?
SELECT pg_is_in_recovery(), pg_last_xact_replay_timestamp(),
       now() - pg_last_xact_replay_timestamp() AS replay_delay;

-- Promote a standby (PostgreSQL 12+)
SELECT pg_promote();
```

### LSN verification before Failover

```bash

```

