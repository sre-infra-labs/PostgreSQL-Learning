# DB Instances

Understanding the DB instance classes & types

## EC2 : Multiple types

`Burstable` - Suitable for workloads whose utilization in general remains below avg.

![Burstable Workload Graph](images/burstable-workload-01.png)

- CPU usage is LOW most of the time
- Allows CPU usage to go above avg

`Memory Optimized` - Suitable for memory intensive workloads

## DB Compute

RDS offers a set of compute options to choose from

![DB Compute](images/db-compute-choices-01.png)

- Number of vCPU
- Amount of memory
- Maximum network bandwidth

## Instance Class Naming

- Always starts with `db`.
- `Memory optimized` = `r` or `x` types
  - db.r3, db.r4, db.r5, db.r6g, db.x2g
- `Burstable` = `t` types
  - db.t2, db.t3, db.t4g

- Suffix `g` in instance type indicates `Graviton` processor (owned by AWS)
  - these graviton processor provide better price performance

## Instance Type

For each instance class there are multiple instance types

`db.r5.` {mnemonic - represents size of the instance}

### Examples : DB Instance Class

Amount of compute, memory, & network available to instance

| Category         | Class            | vCPU | Memory (GiB) | Network performance |
|------------------|------------------|-----:|-------------:|---------------------|
| Memory optimized | `db.r5.8xlarge`  |   32 |          256 | 10 Gbps             |
| Memory optimized | `db.r5.12xlarge` |   48 |          384 | 10 Gbps             |
|                  |                  |      |              |                     |
| Burstable        | `db.t3.medium`   |    2 |            4 | Up to 5 Gbps        |
| Burstable        | `db.t3.large`    |    2 |            8 | Up to 5 Gbps        |
|                  |                  |      |              |                     |
| Graviton         | `db.r6g.8xlarge` |   32 |          256 | 12 Gbps             |
| Graviton         | `db.t4g.large`   |    2 |            8 | Up to 5 Gbps        |


## Local storage

`Local storage` is needed for the Aurora instances

- Used by PostgreSQL for logs, query processing, other housekeeping tasks
- Size of local storage depends on instance type

### Local Storage sizing

Users CANNOT change the size of attached EBS volume

- Local storage may run out !!!

> If only option left is to increase the local storage, then Scale up the DB instance

Monitor the available local storage : `FreeLocalStorage` metric

## I/O performance

- I/O performance depends on the Network Bandwidth
- Independent for the EBS and Aurora storage for MOST classes.
- The `Network bandwidth` available is used for IO against cluster volume
- The `Local storage I/O bandwidth` is used for attached EBS volume

- Both bandwidth depend on instance type

| Class           | vCPU / Memory (GiB) | Max EBS Bandwidth | Max Throughput    | Max 64 KB IOPS | Network Bandwidth |
| :-------------- | :-----------------: | ----------------: | ----------------: | -------------: | ----------------: |
| db.r5.large     |       2 / 16        |  Up to 4,750 Mbps | Up to 593.75 Mbps |          9,500 |     Up to 10 Gbps |
| db.r5.xlarge    |       4 / 32        |  Up to 4,750 Mbps | Up to 593.75 Mbps |          9,500 |     Up to 10 Gbps |
| db.r5.2xlarge   |       8 / 64        |  Up to 4,750 Mbps | Up to 593.75 Mbps |          9,500 |     Up to 10 Gbps |
| db.r5.4xlarge   |      16 / 128       |        4,750 Mbps |       593.75 Mbps |          9,500 |     Up to 10 Gbps |
|-----------------|---------------------|-------------------|-------------------|----------------|-------------------|
| db.r5.8xlarge   |      32 / 256       |        6,800 Mbps |       850.00 Mbps |         13,600 |           10 Gbps |
| db.r5.16xlarge  |      64 / 512       |       13,600 Mbps |     1,700.00 Mbps |         27,200 |           20 Gbps |
|-----------------|---------------------|-------------------|-------------------|----------------|-------------------|
| db.r5.24xlarge  |      96 / 768       |       19,000 Mbps |     2,375.00 Mbps |         38,000 |           25 Gbps |
| db.r6i.8xlarge  |      32 / 256       |       10,000 Mbps |     1,250.00 Mbps |         20,000 |         12.5 Gbps |
| db.r6i.12xlarge |      48 / 384       |       15,000 Mbps |     1,875.00 Mbps |         30,000 |        18.75 Gbps |
| db.r6i.16xlarge |      64 / 512       |       20,000 Mbps |     2,500.00 Mbps |         40,000 |           25 Gbps |
| db.r6i.24xlarge |      96 / 768       |       30,000 Mbps |     3,750.00 Mbps |         60,000 |         37.5 Gbps |
| db.r6i.32xlarge |     128 / 1,024     |       40,000 Mbps |     5,000.00 Mbps |         80,000 |           50 Gbps |


## Select the DB Instance type

Depends on the workload characteristics

- Load spread e.g. blog site with consistent performance may use T-type
- Compute usage e.g. complex SQL joins and filters
- Size of the database e.g., high network bandwidth for I/O performance

## DB Instance Class Availability

depends on AWS Region and PostgreSQL Version

```bash
aws rds describe-orderable-db-instance-options --engine engine --db-instance-class DB_instance_class \
    --query "OrderableDBInstanceOptions[].{EngineVersion:EngineVersion,SupportedEngineModes:SupportedEngineModes[0]}" \
    --output table \
    --region region
```



