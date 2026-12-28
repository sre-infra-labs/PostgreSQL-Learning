# RDS vs Aurora PostgreSQL

Decision depends on multiple factors

- Workload characteristics
- Scaling and DR requirements
- Value of Aurora specific features
- Cost

# Relational Database Service (RDS)

RDS is a **managed** database service.

- No Shell/login to underlying EC2
- Many tasks are taken over by AWS
  - OS Tuning
  - OS Patching
  - DB Installation
  - DB Upgrade
  - Routine maintenance
  - High Availability
  - Monitoring
  - Scaling
  - Backup & Recovery
  - Security
  - Industry compliance
  - Failover & DR
  - Query Optimization
  - Schema Optimization

# How different is Aurora compared to community edition?

Major differences in the storage architecture

- community edition uses attached storage vs Aurora used distributed storage
- reduced i/o leading to better performance
- efficient use of resources (m/r & cpu)
- out of the box high durability due to distributed storage


# Storage

`RDS` PostgreSQL uses Amazon Elastic Block Storage EBS.

`Aurora` storage is purpose built distributed storage that is inherently created across 3 availability zones.

`Aurora storage` is database aware, that means, it understand the postgresql database block and pages, and is tuned for io optimization.

Writes against primary db instance

# Comparison: RDS PostgreSQL vs Aurora PostgreSQL

Limits and timings below were checked against AWS documentation. Items marked "not re-verified" were not checked. AWS documents these as typical values, not guarantees.

| Aspect | RDS PostgreSQL | Aurora PostgreSQL |
|---|---|---|
| Storage size | Up to 64 TiB per instance (you pick the size) | Up to 256 TiB on Aurora PostgreSQL 15.13+, 16.9+, 17.5+; 128 TiB on earlier versions. Grows automatically in 10 GiB steps |
| Scaling factor | Vertical (change instance class, causes restart) | Vertical, plus horizontal read scaling through replicas |
| IOPS | Set by storage type (gp3, io1/io2) and provisioned size | Scales with the distributed storage layer; no IOPS provisioning |
| Read replicas | Up to 15 per source in a Region. Cascaded replicas allow 5 per source at each deeper level | Up to 15 Aurora Replicas per cluster (not re-verified) |
| Replication lag | Asynchronous; AWS does not give a typical figure | Typically 100 ms or less for in-Region replicas |
| Cross-region replication | Cross-region read replicas (asynchronous) | Aurora Global Database: typically under 1 s lag |
| Failover time | Multi-AZ instance: typically 60-120 s. Multi-AZ DB cluster: typically under 35 s | Typically under 60 s, often under 30 s |
| Backups | Automated backups and snapshots | Continuous backup to S3, point-in-time restore within the retention window (not re-verified) |
| Backup performance impact | Not re-verified | Not re-verified |

Aurora does not use PostgreSQL streaming replication. The primary writes redo records to the storage layer, and replicas read the same storage volume. This matches AWS's description of Aurora, but I did not re-verify that page.

# Multi-AZ: Instance Deployment vs Cluster Deployment (RDS)

| | Multi-AZ instance deployment | Multi-AZ DB cluster deployment |
|---|---|---|
| Standby copies | 1 standby in another AZ | 2 readable standbys, each in a different AZ |
| Standby readable | No (standby only takes over on failure) | Yes, the standbys serve read traffic |
| Failover time | Typically 60-120 s | Typically under 35 s |
| Use when | Simple HA, read scaling is not needed | Faster failover, and readable standbys are useful |

Aurora's own HA is different again: the storage is spread across 3 AZs, and failover promotes a replica in another AZ. I did not re-verify this line.

# Sources

- [RDS DB instance storage](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/CHAP_Storage.html)
- [Quotas and constraints for Aurora](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/CHAP_Limits.html)
- [Failing over a Multi-AZ DB cluster](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/multi-az-db-clusters-concepts-failover.html)
- [Failing over a Multi-AZ DB instance](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Concepts.MultiAZ.Failover.html)
- [Read replica configuration with PostgreSQL](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_PostgreSQL.Replication.ReadReplicas.Configuration.html)
- [Cascading read replicas with RDS for PostgreSQL](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_PostgreSQL.Replication.ReadReplicas.Cascading.html)
- [High availability for Aurora](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Concepts.AuroraHighAvailability.html)
- [Aurora Global Database switchover and failover](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/aurora-global-database-disaster-recovery.html)
- [Replication with Aurora](https://docs.aws.amazon.com/AmazonRDS/latest/AuroraUserGuide/Aurora.Replication.html)
