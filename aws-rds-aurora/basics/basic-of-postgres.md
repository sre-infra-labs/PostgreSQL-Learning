# Basic of Postgres

## Process and Memory Architecture

```mermaid
flowchart TB
    subgraph Clients
        C1[Client 1]
        C2[Client 2]
        Pool[Connection pooler<br/>PgBouncer / RDS Proxy]
    end

    PM["Postmaster<br/>(main postgres process)"]

    subgraph Backends["Backend processes (one per connection)"]
        B1[Backend 1]
        B2[Backend 2]
    end

    subgraph Background["Background processes"]
        WW[WAL writer]
        CK[Checkpointer]
        BW[Background writer]
        AV[Autovacuum launcher]
        AR[WAL archiver]
        ST[Stats collector / cumulative stats]
    end

    subgraph SharedMem["Shared memory"]
        SB["Shared buffers<br/>(8 kB pages)"]
        WB["WAL buffers"]
    end

    DISK[("Data files + WAL segments<br/>on persistent storage")]

    C1 --> PM
    C2 --> PM
    PM -. "fork per connection" .-> B1
    PM -. "fork per connection" .-> B2
    PM --> WW & CK & BW & AV & AR & ST
    Pool --> PM
    B1 --> SB
    B2 --> SB
    B1 --> WB
    B2 --> WB
    WW --> WB
    WW --> DISK
    CK --> SB
    CK --> DISK
    BW --> SB
    BW --> DISK
    SB --> DISK
    AR --> DISK
```

### Components

- **Postmaster**: the main `postgres` process. Listens for connections, forks a backend per client connection, and starts and supervises the background processes.
- **Backend processes**
  - One OS process per client connection. The maximum is controlled by `max_connections`, and each backend uses RAM (`work_mem` per sort/hash operation), so the value should be sized against RAM and CPU.
  - Each backend is expensive. Use connection pooling (PgBouncer, RDS Proxy, or the application's pool) when many short-lived clients connect.
- **Shared buffers**: PostgreSQL's own cache of 8 kB data pages, shared by all backends. It sits on top of the OS page cache, so the same data can be cached twice.
- **WAL buffers**: in-memory area where WAL records are staged before they are written to WAL files.
- **Memory settings**
  - `shared_buffers`: size of the shared cache (commonly about 25% of RAM as a starting point).
  - `work_mem`: memory per sort, hash or bitmap operation. One query can use several of these, and each backend can run several queries in parallel.
  - `maintenance_work_mem`: memory for `VACUUM`, `CREATE INDEX` and similar maintenance operations.
- **OOM killer**: if the OS runs out of memory, it may kill a backend or the postmaster. The usual result is a crash and crash recovery. Keep `work_mem` and `max_connections` within what the machine can hold.
- **Buffer cache hit ratio** = `blks_hit / (blks_hit + blks_read)`. Read it from `pg_stat_database`. A ratio well below about 99% on an OLTP workload usually means the working set does not fit in cache.

```sql
SELECT datname,
       blks_hit,
       blks_read,
       round(blks_hit::numeric / nullif(blks_hit + blks_read, 0), 4) AS cache_hit_ratio
FROM pg_stat_database
WHERE datname = current_database();
```

## Query Processing Flow

### Client query path

```mermaid
sequenceDiagram
    autonumber
    participant App as Client / App
    participant PM as Postmaster
    participant BE as Backend process
    participant SB as Shared buffers
    participant OS as OS / Disk

    App->>PM: Connect (TCP / Unix socket)
    PM->>BE: fork() new backend
    BE-->>App: Authentication (pg_hba.conf) and ready
    App->>BE: SQL query (simple or extended protocol)
    BE->>BE: Parser: syntax check, build parse tree
    BE->>BE: Analyzer: resolve names and types against catalogs
    BE->>BE: Rewriter: apply rules and expand views
    BE->>BE: Planner: choose plan using pg_statistic and costs
    BE->>BE: Executor: run plan node by node
    BE->>SB: Read pages (buffer hit)
    alt Page not in shared buffers
        SB->>OS: Read 8 kB page (may hit OS cache)
        OS-->>SB: Page loaded
    end
    SB-->>BE: Tuples
    BE-->>App: Result rows
    Note over App,BE: Writes add WAL records, see WAL section
```

### Pipeline in detail

```mermaid
flowchart LR
    Q["SQL text"] --> P["Parser<br/>syntax check"]
    P -->|"parse tree"| A["Analyzer / transformer<br/>name and type resolution"]
    A -->|"query tree"| R["Rewriter<br/>rules, views, RLS"]
    R -->|"rewritten query tree"| PL["Planner / optimizer<br/>cost-based plan choice"]
    PL -->|"query plan"| E["Executor<br/>iterates plan nodes"]
    S[("pg_statistic<br/>filled by ANALYZE")] -.-> PL
    E --> BM["Buffer manager<br/>shared buffers"]
    BM --> D[("Data files")]
    E --> RES["Result set to client"]
```

- **Parser**: checks SQL syntax and builds a raw parse tree. It does not check that tables or columns exist.
- **Analyzer** (transformer): looks up tables, columns, functions and types in the system catalogs and produces a query tree.
- **Rewriter**: applies rewrite rules, expands views, and adds row-level security policies.
- **Planner / optimizer**: estimates the cost of possible plans (sequential scan, index scan, join order and join method) and picks the cheapest. Its estimates come from statistics in `pg_statistic`, which `ANALYZE` updates. Autovacuum runs `ANALYZE` automatically.
- **Executor**: runs the chosen plan. Each plan node pulls rows from its children, and the data comes through the buffer manager.
- **Statistics**: PostgreSQL 15 and later replaced the old statistics collector process with a shared-memory cumulative statistics system. Views such as `pg_stat_user_tables` and `pg_stat_database` still report the activity counters.

## Write Ahead Log (WAL)

### Write path

```mermaid
flowchart LR
    U["UPDATE / INSERT"] --> WB["1. Write WAL record<br/>to WAL buffers"]
    WB --> DP["2. Change page in<br/>shared buffers<br/>(page becomes dirty)"]
    DP --> C{"COMMIT"}
    C --> F["3. Flush WAL to<br/>WAL segment on disk<br/>(WAL writer / backend)"]
    F --> OK["4. Acknowledge commit<br/>to client"]
    DP -. "later, asynchronously" .-> DF["Dirty page written to<br/>data file by checkpointer<br/>or background writer"]
```

- Before a data page is changed in shared buffers, the change is recorded as a WAL record in the WAL buffers. This is the write-ahead rule.
- A page that has been changed in memory but not yet written to its data file is a **dirty page**.
- The **WAL writer** process flushes WAL buffers to WAL files on persistent storage in the background. A backend also flushes WAL when it commits.
- Each transaction produces one or more **XLOG records** (WAL records). Each record has a unique **Log Sequence Number (LSN)**, which is its byte position in the WAL stream.
- WAL is stored in **segments**, 16 MB files by default, under `pg_wal/`.
- A transaction is reported as committed only after its commit record is flushed to a WAL segment on disk (when `synchronous_commit` is on, the default). This is what makes commits durable without writing every data page at commit time.

## Checkpointing

A checkpoint is the point at which all data files reflect every change recorded in the WAL up to that point. After a checkpoint, WAL before its redo point is no longer needed for crash recovery.

```mermaid
flowchart TD
    T["Trigger: checkpoint_timeout elapsed,<br/>max_wal_size approached,<br/>or CHECKPOINT command"] --> R["Checkpointer records REDO point<br/>(current LSN, in memory)"]
    R --> CW["Write CHECKPOINT record to WAL"]
    CW --> FL["Flush all dirty shared buffers<br/>written before the checkpoint to data files<br/>(I/O spike here)"]
    FL --> FS["fsync data files"]
    FS --> PC["Update pg_control with<br/>location of checkpoint record<br/>and REDO point"]
    PC --> OLD["Old WAL segments before redo point<br/>are recycled or archived"]
```

- The **checkpointer** process performs the checkpoint.
- It starts by recording a **REDO point** in memory (the LSN where replay would have to start).
- It then writes a `CHECKPOINT` record to the WAL.
- It writes the dirty pages that existed before the checkpoint to the data files (this is the I/O spike), then `fsync`s them.
- It updates `pg_control` with the location of the checkpoint record. `pg_controldata` shows these values. See `pg_control` below.

### Checkpoint frequency

Checkpoints run when either limit is reached:

- `checkpoint_timeout`: maximum time between automatic checkpoints.
- `max_wal_size`: soft limit on WAL that can accumulate between checkpoints.

```sql
SHOW checkpoint_timeout;  -- default = 5min
SHOW max_wal_size;        -- default = 1GB
```

- A checkpoint can be started manually with the `CHECKPOINT` command (requires superuser or `pg_checkpoint` role).
- Frequent checkpoints shorten crash recovery time but increase I/O. Infrequent checkpoints reduce I/O but make recovery slower and use more disk for WAL.

### pg_control

`pg_control` is a small binary file in the data directory at `global/pg_control`. It records the cluster state and the location of the last checkpoint. PostgreSQL reads it first on startup. Use `pg_controldata` to read it.

```bash
pg_controldata "$PGDATA"
```

Useful fields: `Database cluster state`, `Latest checkpoint location`, `Latest checkpoint's REDO location`, and `Time of latest checkpoint`.

## Crash Recovery

Crash recovery runs when the server starts and `pg_control` shows that the cluster did not shut down cleanly (for example after a power loss, OOM kill, or `kill -9` of the postmaster).

```mermaid
flowchart TD
    START["Postmaster starts"] --> CTL["Read pg_control"]
    CTL --> STATE{"Cluster state =<br/>shut down cleanly?"}
    STATE -- Yes --> OPEN["Open for connections"]
    STATE -- No --> REDO["Start from REDO point of<br/>last checkpoint"]
    REDO --> REPLAY["Replay WAL records forward<br/>to end of WAL<br/>(full-page images fix torn pages)"]
    REPLAY --> NOUNDO["No UNDO phase: uncommitted<br/>changes are simply not visible<br/>(commit status kept in pg_xact)"]
    NOUNDO --> EOR["End-of-recovery checkpoint"]
    EOR --> RECYCLE["Remove or recycle old WAL"]
    RECYCLE --> OPEN
    OPEN --> DONE["Accept client connections"]
```

- The postmaster reads `pg_control`. If the state is anything other than `shut down`, it starts crash recovery.
- Recovery starts at the **REDO point** of the last checkpoint and replays WAL forward to the end of the valid WAL.
- Each WAL record is applied to the page it describes. The first change to a page after a checkpoint writes a full-page image to WAL (`full_page_writes`, on by default). This protects against torn pages, where a partial write left a page half old and half new.
- PostgreSQL does not need an UNDO phase. Uncommitted changes from crashed transactions stay in the data files but are ignored, because their transaction status is recorded as not committed.
- When replay is complete, PostgreSQL writes an end-of-recovery checkpoint, updates `pg_control`, and opens the cluster for connections.
- Recovery time depends on the amount of WAL since the last checkpoint. This is why `checkpoint_timeout` and `max_wal_size` matter.

## Background Writer

The **background writer** (`bgwriter`) writes dirty pages from shared buffers to data files in the background, before a checkpoint or a backend needs to evict them.

```mermaid
flowchart LR
    BW["Background writer<br/>wakes every bgwriter_delay"] --> SCAN["Scan clock-sweep<br/>for LRU dirty buffers"]
    SCAN --> W["Write up to bgwriter_lru_maxpages<br/>dirty buffers to OS"]
    W --> DATA[("Data files")]
    BE["Backend needs a free buffer"] --> CHK{"Clean buffer<br/>available?"}
    CHK -- Yes --> USE["Use it"]
    CHK -- No --> WRITE["Backend writes dirty buffer itself<br/>(slower, avoid this)"]
```

- Its goal is to keep a supply of clean buffers ready, so backends rarely have to write pages themselves.
- It does not fsync data files. The checkpointer does that.
- Key settings:
  - `bgwriter_delay`: sleep between rounds (default 200ms).
  - `bgwriter_lru_maxpages`: maximum pages written per round (default 100).
  - `bgwriter_lru_multiplier`: how far ahead of recent demand to write (default 2.0).
- Check its activity with `pg_stat_bgwriter` (in PostgreSQL 17 and later, much of this moved to `pg_stat_checkpointer`). If `buffers_backend` is high relative to `buffers_clean`, backends are doing writes that the background writer should be doing.

## WAL Archiver

The WAL archiver process copies completed WAL segments to an archive location, using `archive_command` or `archive_library`. Once a segment is archived and no longer needed for crash recovery, it can be removed from `pg_wal/`.

```mermaid
flowchart LR
    SEG["Completed WAL segment<br/>in pg_wal/"] --> ARC["WAL archiver process"]
    ARC --> AC["archive_command / archive_library"]
    AC --> STORE[("Archive: S3, NFS, etc.")]
    STORE --> PITR["Point-in-time recovery<br/>base backup + archived WAL"]
    SEG -. "after archived and<br/>before last checkpoint" .-> FREE["Space freed in pg_wal/"]
```

- Frees space on primary storage, because archived segments can be removed from `pg_wal/`.
- Archived WAL, together with a base backup, allows point-in-time recovery (PITR) to any time in the archived range.
- Check its status with the `pg_stat_archiver` view. A growing `failed_count` means `pg_wal/` will keep growing until archiving works again.

## Aurora PostgreSQL note

Aurora PostgreSQL keeps the PostgreSQL query engine but uses a different storage layer. The compute instance sends redo log records to a distributed storage service, which applies them to the data. Concepts such as the query pipeline, shared buffers, and `pg_stat_*` views still apply. Checkpoint and storage behaviour differs from a self-managed server, so check AWS documentation before relying on the sections above for Aurora-specific tuning.
