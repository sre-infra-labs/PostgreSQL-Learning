# Tool: psql

Terminal based interactive front-end to PostgreSQL

- Run queries
- Carry out administrative tasks on the database

# Tool: pgAdmin

Web based GUI tool for management of PostgreSQL

# Tool: pgbench

Run a benchmark test on PostgreSQL

- Generates SQL load
- Measures the performance in terms of Transactions per Second (TPS)
- Loosely based on TPC-B test

# Configuration

Managed in configuration files, mainly `postgresql.conf`

- Name-value parameters

# Configuration changes

- Update the config file and use `pg_ctl reload` (or `SELECT pg_reload_conf();`) to reload
- Override the default parameters for databases and roles
  - `ALTER DATABASE ..`
  - `ALTER ROLE ..`
- Change the parameter for a client session
  - `SHOW <config parameter>`
  - `SET <config parameter> = <value>`
- Some parameters are static and only take effect after a server restart

## AWS RDS and Aurora note

- You do not edit `postgresql.conf` directly on RDS or Aurora
- Set parameters in a **DB parameter group** (RDS) or a **DB cluster parameter group** (Aurora)
  - Use the console, CLI (`aws rds modify-db-parameter-group`) or IaC
- Dynamic parameters apply without a restart; static parameters need a reboot
- `ALTER DATABASE`, `ALTER ROLE` and `SET` still work for parameters that the user is allowed to change

# PostgreSQL Logs

Configuration managed by way of config parameters

- Destination - stderr
  - log/postgresql.log
- `logging_collector = on`
  - Writes out the log files to file system
- Parameters control when/what to log
  - For example `log_min_duration_statement` and `log_statement`

## AWS RDS and Aurora note

- Log files are available from the console, or with `aws rds describe-db-log-files` and `aws rds download-db-log-file-portion`
- Logs can be published to Amazon CloudWatch Logs using the log exports setting
- `pg_ctl` and direct file access to the data directory are not available

# PostgreSQL Catalog

Stores the metadata about database and cluster

- System catalog is a schema with tables and view
  - Schema: `pg_catalog`
- Data in `pg_catalog` is managed by PostgreSQL
  - Read it with queries and views; do not modify it directly
- The same catalog is available on RDS and Aurora, so queries against `pg_catalog` and `pg_stat_*` views work as they do on a self-managed server
