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
