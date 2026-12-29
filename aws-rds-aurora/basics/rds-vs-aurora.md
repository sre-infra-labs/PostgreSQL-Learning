# RDS vs Aurora PostgreSQL

Choosing between them is a trade-off between control, cost, scaling, and recovery targets. Start from the requirements, not the product names.

Factors to weigh:
- Workload: read/write ratio, connection count, data size and growth
- Availability and DR: RTO (how long downtime is acceptable), RPO (how much data loss is acceptable), and whether cross-Region recovery is needed
- Aurora-specific features and whether the workload needs them
- Cost, including storage, I/O, and instance pricing
- Operational effort your team can take on

---

## Amazon RDS for PostgreSQL

RDS is a **managed** database service. You get a PostgreSQL instance, but no shell or login to the underlying EC2 host.

AWS takes over many DBA tasks:
- OS tuning and patching
- Database installation and minor version upgrades
- Routine maintenance windows
- High availability (Multi-AZ)
- Monitoring hooks and automated backups
- Failover and DR options

You still own:
- Schema and index design
- Query optimization
- Parameter tuning (within the parameter groups RDS allows)
- Security configuration, roles, and access
- Choosing the right instance class and storage type

---

## Aurora PostgreSQL

Aurora is AWS's own PostgreSQL-compatible engine. The big difference is the storage layer.

- **Community PostgreSQL** uses attached block storage. Each instance keeps its own copy of the data, and replicas receive WAL through streaming replication.
- **Aurora** uses a distributed, shared storage volume. The compute instances write redo records to that volume, and replicas read the same volume. Adding a replica does not copy the data.

Consequences of this design:
- Replicas add little storage cost and no extra copies of the data.
- Replication lag is low, because replicas don't replay WAL from the primary.
- Storage grows automatically, without pre-provisioning.

Aurora does not use PostgreSQL streaming replication between the writer and its replicas. This matches AWS's description of Aurora, but the specific page has not been re-checked.

---

## Storage

| | RDS PostgreSQL | Aurora PostgreSQL |
|---|---|---|
| Storage type | EBS volumes (gp3, io1/io2) | Shared distributed storage volume |
| Provisioning | You choose the size and IOPS | Grows automatically in 10 GiB steps |
| Maximum size | 64 TiB per instance | 256 TiB on Aurora PostgreSQL 15.13+, 16.9+, and 17.5+. 128 TiB on earlier versions |
| Maximum table size | Not listed here | 32 TiB per table |

---

## Comparison

| Aspect | RDS PostgreSQL | Aurora PostgreSQL |
|---|---|---|
| Read replicas | Up to 15 per source in a Region. Cascaded replicas allow 5 per source at each deeper level | Up to 15 Aurora Replicas per cluster (not re-verified) |
| Replication lag | Asynchronous. AWS gives no typical figure | Typically 100 ms or less for in-Region replicas |
| Cross-Region replication | Cross-Region read replicas (asynchronous) | Aurora Global Database, typically under 1 s lag |
| Failover time | Multi-AZ instance: typically 60–120 s. Multi-AZ DB cluster: typically under 35 s | Typically under 60 s, often under 30 s |
| Backups | Automated backups and snapshots | Continuous backup to S3 with point-in-time restore inside the retention window (not re-verified) |
| Backup performance impact | Not re-verified | Not re-verified |
| Scaling | Vertical (change the instance class, causes a restart) and read replicas | Vertical, plus horizontal read scaling through replicas. Serverless v2 option |
| Cost drivers | Instance hours, storage, I/O on some storage types | Instance or ACU hours, storage, I/O charges in the standard configuration |

---

## Multi-AZ deployment options (RDS)

| | Multi-AZ instance | Multi-AZ DB cluster |
|---|---|---|
| Standby copies | 1 standby in another AZ | 2 readable standbys, each in a different AZ |
| Standby readable | No | Yes |
| Failover time | Typically 60–120 s | Typically under 35 s |

Aurora's HA works differently. Its storage spans 3 AZs, and failover promotes a replica in another AZ (not re-verified).

---

## Choosing between them

**Choose RDS PostgreSQL when:**
- Cost matters most and the workload is steady and moderate.
- Read scaling needs are small. A Multi-AZ instance with one or two replicas is enough.
- You want the closest match to community PostgreSQL behavior, including extensions and version timing.
- You want an easier exit later, for example moving to self-managed PostgreSQL.

**Choose Aurora PostgreSQL when:**
- Read scaling is a core requirement, and you need many replicas with low lag.
- Failover must be fast and predictable.
- Cross-Region DR needs a low RPO and RTO. Global Database fits this.
- Storage growth is hard to predict, and you don't want to manage volume sizes.
- You need fast copies for dev or test. Aurora cloning is useful here (not re-verified).
- Traffic is spiky, and Serverless v2 fits the load pattern.

**Trade-offs to mention:**
- Replicas share one storage volume, so a storage-layer problem affects every instance in the cluster.
- The I/O charges in the standard configuration can dominate the bill for I/O-heavy workloads.
- Extension lists and version support differ from RDS PostgreSQL. Check the extensions you need before you commit.

**Self-managed PostgreSQL** (Patroni, etcd, pgBackRest, as in this repo) is a third option. It gives the most control and the most operational work. It makes sense when you need settings RDS and Aurora don't allow, or when running your own stack costs less than the managed options.

---

## Interview questions

**Why would you choose RDS over Aurora?**
Start by asking about the SLA, the read/write mix, growth, and budget. RDS fits steady workloads that don't need many replicas or fast cross-Region recovery, and it costs less to run. It also keeps the behavior closest to community PostgreSQL.

**When does Aurora's shared storage matter in practice?**
It matters when you need many read replicas, fast replica creation, and low replication lag, and when you don't want to manage storage volumes. Its downside is that a storage-layer problem affects the whole cluster.

**How would you pick a Multi-AZ option on RDS?**
Use a Multi-AZ instance for simple HA. Use a Multi-AZ DB cluster when faster failover matters, or when the standbys should serve reads.

**How do you meet an RPO of 1 hour on RDS or Aurora?**
Point-in-time restore is the main tool here. On RDS it relies on transaction logs that are uploaded periodically (not re-verified, check the timing against the docs). Aurora continuously backs up to S3 (not re-verified). Confirm the actual recovery point with a restore test, not from the settings alone. This repo's self-managed setup uses pgBackRest WAL archiving with archive_timeout = 300 s, which is what keeps its RPO within 1 hour.

---

## Aurora-specific features

These features exist only in Aurora (not in RDS PostgreSQL). Each one is a reason to pick Aurora, and each one has a cost or limit to check.

### Aurora Global Database

A primary cluster in one Region replicates storage-level changes to up to 5 secondary Aurora clusters in other Regions.

- Replication runs at the storage layer, not through PostgreSQL logical or streaming replication. Typical lag is under 1 second.
- Secondary clusters are read-only. They can serve local reads for users in that Region.
- Two recovery paths:
  - **Managed planned failover (switchover):** swaps the primary and a secondary with no data loss. Use it for region maintenance or DR drills.
  - **Unplanned failover:** promotes a secondary when the primary Region is down. Some data may be lost, and the RPO depends on the replication lag at that moment.
- Monitor lag with the `aurora_global_db_status()` and `aurora_global_db_instance_status()` functions. Lag can rise during an unplanned event even though read replicas stay up.
- Compare with RDS: RDS uses cross-Region read replicas, which are asynchronous with no typical lag figure from AWS. Global Database is the Aurora answer when you need a low RPO and RTO across Regions.

### Aurora Serverless v2

No instance sizing up front. Capacity is set in Aurora Capacity Units (ACU). Each ACU is roughly 2 GiB of memory with matching CPU and network.

- Scales in small steps while the database runs. It does not need a restart to change size.
- **Scale to zero:** set the minimum capacity to 0 ACUs and configure an idle timeout. The instance pauses after that idle period and resumes on the next connection.
  - Needs Aurora PostgreSQL 16.3, 15.7, 14.12, 13.15, or later.
  - Pausing is blocked while logical replication is enabled on the writer.
  - Scheduled jobs such as `pg_cron` do not wake a paused instance. Connect first, or the job will not run.
  - A resumed instance can come back at lower capacity than before. Retry connections that fail on the first attempt.
- Good fit for intermittent, unpredictable, or low-traffic workloads, dev and test environments, and spiky apps.
- Watch the cost: an always-busy Serverless v2 workload can cost more than an equivalent provisioned instance. Model both before choosing.

### Cluster cache management (CCM)

After a failover, the new writer starts with a cold buffer cache, so queries run slower until the cache warms up.

- With CCM on, Aurora keeps a designated replica's buffer cache in sync with the writer's.
- That replica is the failover target, so it comes up with a warm cache.
- Set it up with the cluster parameter group and the failover priority (promotion tier) of the replica. Check the exact parameter names for your engine version.
- Trade-off: the designated replica is used for failover, so it needs enough capacity to act as the writer.

### Cloning

A clone is a new, independent Aurora cluster that starts from the source's data. It is created in minutes, regardless of database size.

- Clones use copy-on-write. Storage is shared until either side changes a page, so a new clone adds almost no storage at first.
- Storage cost grows with the changes made to the source or the clone after cloning.
- Official docs allow up to 15 copy-on-write clones per source. After that, a new clone is a full copy, which takes longer and costs more.
- Open question: the docs do not clearly say how the 15-clone limit applies to clones of clones. Check before you design a dev/test workflow around it.
- Cross-VPC cloning is supported, so a clone can live in another VPC.
- Good for dev and test copies, load testing against production-sized data, and checking a major-version upgrade before it touches production.

### Query Plan Management (QPM)

QPM is built on the `apg_plan_mgmt` extension. It controls which query plans the optimizer is allowed to use, which helps keep performance stable after upgrades or statistics changes.

- **Capture:** record the plans the optimizer produces for each query.
- **Approve:** mark a plan as approved. Only approved plans are used when plan baselines are enforced.
- **Replicas:** plan capture can also run on Aurora Replicas. It needs the `postgres_fdw` extension and `rds_superuser`. Call `create_replica_plan_capture` on the writer, using the cluster endpoint so it survives failover. Run it again if the endpoint, password, or port changes.
- After you delete a plan on a replica, call `apg_plan_mgmt.reload()` so the deletion takes effect.
- Use it when a plan regression after an upgrade or an `ANALYZE` run hurts production. Test the approved plans in staging first.

### Other Aurora PostgreSQL features worth knowing

- **Aurora I/O-Optimized:** a cluster configuration with no per-I/O charges and higher instance and storage prices. It can cut the bill for I/O-heavy workloads. Compare the two configurations with your real I/O numbers.
- **Babelfish for Aurora PostgreSQL:** accepts T-SQL and the SQL Server wire protocol. Useful when moving a SQL Server app without rewriting its queries.
- **Aurora Limitless Database:** horizontal write scaling across multiple writer instances for PostgreSQL. A separate feature with its own trade-offs. Check the current docs for region and version support.
- **Zero-ETL integrations:** replicate Aurora data to services such as Amazon Redshift without building a pipeline.
- **Blue/green deployments:** RDS feature for controlled upgrades. A staging copy is synced, tested, then switched over. Works with Aurora clusters too.

---

# Aurora Versions

Aurora manages its own versions, release cycles & timelines

- Aurora release minor version quarterly
- Not all versions/features are available in all regions

```psql
select version();

select aurora_version();

```

# Which one to choose

| If this is true | Choose | Notes |
|---|---|---|
| DB size > 64 TiB | Aurora | |
| IOPS > 80k | Aurora | |
| You need small instance types | RDS | RDS has more instance types; small instances are only on RDS |
| Read replicas needed > 5 | Aurora | |
| In-region replication latency < 100 ms is required | Aurora | |
| Cross-region replication latency < 1 s is required | Aurora | |
| Failover within a region must be < 30 s | Aurora | |
| Low RTO/RPO across regions is required | Aurora | |
| Snapshot copying to DR is not acceptable as the DR strategy | Aurora | |
| Performance degradation is acceptable (no Cluster Cache Management needed) | RDS | |
| Cloning, Query Plan Management (QPM) or Serverless are useful | Aurora | |
| Fixed, predictable cost is required | RDS | Aurora has a fixed cost plus a variable storage cost from its storage features |

---

## Sources

- [RDS DB instance storage](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/CHAP_Storage.html)
- [Quotas and constraints for Aurora](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/CHAP_Limits.html)
- [Failing over a Multi-AZ DB cluster](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/multi-az-db-clusters-concepts-failover.html)
- [Failing over a Multi-AZ DB instance](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Concepts.MultiAZ.Failover.html)
- [Read replica configuration with PostgreSQL](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_PostgreSQL.Replication.ReadReplicas.Configuration.html)
- [Cascading read replicas with RDS for PostgreSQL](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_PostgreSQL.Replication.ReadReplicas.Cascading.html)
- [High availability for Aurora](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Concepts.AuroraHighAvailability.html)
- [Aurora Global Database switchover and failover](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-global-database-disaster-recovery.html)
- [Replication with Aurora](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Aurora.Replication.html)
- [Aurora global database status](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora_global_db_status.html)
- [Scaling Aurora Serverless v2 to zero ACUs with automatic pause and resume](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-serverless-v2-auto-pause.html)
- [Cloning a volume for an Aurora DB cluster](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Aurora.Managing.Clone.html)
- [Capturing Aurora PostgreSQL execution plans in replicas](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/AuroraPostgreSQL.QPM.Plancapturereplicas.html)
