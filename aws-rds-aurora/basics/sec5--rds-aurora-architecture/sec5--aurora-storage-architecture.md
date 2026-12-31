## Understanding Aurora Architecture

## Traditional RDBMS Storage

Attached Instance or Network Storage

## Aurora storage

Distributed storage built for high availability & durability

![Aurora Storage](images/aurora-storage-01.png)

- Storage nodes spread across multiple AZs
- DB compute connects to storage over network
- Offloads storage processing to the storage node's compute

## Storage Node

Built with EC2 instances and high-performance SSD (io1/io2)

![Storage Node](images/storage-node-01.png)

- Node is Database aware.
  - It understand page/block structure.
  - Carries out log processing
    - Apply WAL records to underlying storage

## Protection group

Storage is added to Aurora cluster in 10 GB logical blocks

![Protection Group](images/aurora-protection-group.png)

- 6 copies of data across 3 AZ
- 2 copies in each AZ

Nodes that are part of same protection group are called `peers`

## Gossip

Peers keep each other up to date using a `Gossip` protocol.

![Protection Group](images/aurora-protection-group.png)

- Data synchronization | consistency
- Peers provides all of its data to a node that is undergoing full recovery

## Self Healing

Continuous node health checks & replacements

![Node self healing](images/node-self-healing-01.png)

- Pro-active replacement of nodes
- No impact on DB availability or performance

## Dynamic sizing

Automatically scales up the storage in 10 GB logical blocks

- A new cluster starts with a single protection group
- Additional protection groups added as the storage needs to grow

![Additional Protection Group](images/additional-protection-group-01.png)

## Cluster Volume

A set of protection groups allocated to the Aurora cluster

![Cluster Volume](images/aurora-cluster-volume.png)

## Multi attach

Aurora storage is shared by All instances in the cluster

![Multi Attach](images/aurora-storage-multi-attach-01.png)

- Upto 16 DB servers can share the storage

- No data replication as storage level

## Nodes : Multi tenancy

Storage nodes are shared across multiple Aurora clusters

![Nodes : Multi tenancy](images/aurora-multi-tenancy.png)

- Aurora ensures isolation
- Internally maintains metadata in DynamoDB



