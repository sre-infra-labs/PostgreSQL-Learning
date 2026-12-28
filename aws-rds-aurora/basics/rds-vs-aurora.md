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
  - High Availabilty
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

RDS PostgreSQL uses Amazon Elastic Block Storage EBS.





