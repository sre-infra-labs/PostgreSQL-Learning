# DR Switchover Guide - Real Disaster Switchover

In graceful switchover, DBA coordinates with application teams to perform a graceful switchover.
DBA controls the unavailability of primary cluster nodes, and application teams perform a graceful
shutdown of their respective applications.

In real disaster switchover, DBA coordinates with application teams to perform a real disaster switchover.
DBA has to promote standby cluster to primary without any coordination with application teams.

## Topology Reference

| Cluster                         | Members        | Role           | Container IP | VIP                 |
| ------------------------------- | -------------- | -------------- | ------------ | ------------------- |
| **Primary** (before switchover) | docpg-cls2-pg1 | Leader         | 172.18.0.21  | 172.18.0.20 (write) |
|                                 | docpg-cls2-pg2 | Sync Replica   | 172.18.0.22  | 172.18.0.19 (read)  |
|                                 | docpg-cls2-pg3 | Async Replica  | 172.18.0.23  | —                   |
| **Standby** (before switchover) | docpg-cls2-pg4 | Standby Leader | 172.18.0.24  | —                   |

The physical replication slot **`standby_cluster_slot`** on the primary cluster leader is provisioned
and maintained automatically by Patroni (configured in `hosts.yml` via
`patroni_standby_cluster_slot_name`). **No manual slot creation or deletion is needed at any
point during this procedure.**

---

## Real DR Switchover — Step-by-Step Runbook

> This procedure performs a **planned, zero-data-loss switchover** of the active primary from
> the original primary cluster (pg1/pg2/pg3) to the standby cluster (pg4), then reconfigures
> the original primary cluster as the new standby.
>
> All commands run via `docker exec` — no SSH required. `psql` authenticates using
> `/root/.pgpass` inside each container.

---
cd ~/GitHub/PostgreSQL-Learning/playbook-install-pg-cluster-docker-etcd

### Step 0 - Check current `standby_cluster` config on both primary & standby cluster side

```bash
echo "=== Primary Cluster (docpg-cls2-pg1) ==="
docker exec docpg-cls2-pg1 \
    patronictl -c /etc/patroni/patroni.yml show-config docpg-cls2 | grep -A5 standby_cluster
echo "=== Standby Cluster (docpg-cls2-pg4) ==="
docker exec docpg-cls2-pg4 \
    patronictl -c /etc/patroni/patroni.yml show-config docpg-cls2 | grep -A5 standby_cluster

echo "=== Primary Cluster (docpg-cls2-pg1) ==="
docker exec docpg-cls2-pg1 \
    patronictl -c /etc/patroni/patroni.yml list
echo "=== Standby Cluster (docpg-cls2-pg4) ==="
docker exec docpg-cls2-pg4 \
    patronictl -c /etc/patroni/patroni.yml list
```

> Output
```
|------------$ echo "=== Primary Cluster (docpg-cls2-pg1) ==="
docker exec docpg-cls2-pg1 \
    patronictl -c /etc/patroni/patroni.yml show-config docpg-cls2 | grep -A5 standby_cluster
echo "=== Standby Cluster (docpg-cls2-pg4) ==="
docker exec docpg-cls2-pg4 \
    patronictl -c /etc/patroni/patroni.yml show-config docpg-cls2 | grep -A5 standby_cluster

=== Primary Cluster (docpg-cls2-pg1) ===
  standby_cluster_slot:
    type: physical
synchronous_mode: true
synchronous_mode_strict: false
synchronous_node_count: 1
ttl: 30

=== Standby Cluster (docpg-cls2-pg4) ===
standby_cluster:
  host: 172.18.0.20
  port: 5432
  primary_slot_name: standby_cluster_slot
synchronous_mode: true
synchronous_mode_strict: false
synchronous_node_count: 1
ttl: 30


|------------$ echo "=== Primary Cluster (docpg-cls2-pg1) ==="
docker exec docpg-cls2-pg1 \
    patronictl -c /etc/patroni/patroni.yml list
echo "=== Standby Cluster (docpg-cls2-pg4) ==="
docker exec docpg-cls2-pg4 \
    patronictl -c /etc/patroni/patroni.yml list

=== Primary Cluster (docpg-cls2-pg1) ===
+ Cluster: docpg-cls2 (7649716325149331488) --+-----------+----+-----------+------------------+
| Member         | Host        | Role         | State     | TL | Lag in MB | Tags             |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg1 | 172.18.0.21 | Leader       | running   |  2 |           |                  |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg2 | 172.18.0.22 | Sync Standby | streaming |  2 |         0 |                  |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg3 | 172.18.0.23 | Replica      | streaming |  2 |         0 | nofailover: true |
|                |             |              |           |    |           | nosync: true     |
+----------------+-------------+--------------+-----------+----+-----------+------------------+

=== Standby Cluster (docpg-cls2-pg4) ===
+ Cluster: docpg-cls2 (7649716325149331488) ----+-----------+----+-----------+------------------+
| Member         | Host        | Role           | State     | TL | Lag in MB | Tags             |
+----------------+-------------+----------------+-----------+----+-----------+------------------+
| docpg-cls2-pg4 | 172.18.0.24 | Standby Leader | streaming |  2 |           |                  |
+----------------+-------------+----------------+-----------+----+-----------+------------------+
| docpg-cls2-pg5 | 172.18.0.25 | Replica        | streaming |  2 |         0 |                  |
+----------------+-------------+----------------+-----------+----+-----------+------------------+
| docpg-cls2-pg6 | 172.18.0.26 | Replica        | streaming |  2 |         0 | nofailover: true |
|                |             |                |           |    |           | nosync: true     |
+----------------+-------------+----------------+-----------+----+-----------+------------------+
```


### Step 1 - Create test tables for data less testing
```bash
docker exec -it docpg-cls2-pg1 bash
patronictl list

-- Run on leader node
psql -h localhost -U postgres -d dba << 'EOF'
CREATE EXTENSION IF NOT EXISTS citext;

CREATE TABLE IF NOT EXISTS public.repl_test
(   id serial primary key,
    create_datetime timestamptz NOT NULL DEFAULT CURRENT_TIMESTAMP,
    action          citext NOT NULL
);

INSERT INTO public.repl_test (action)
VALUES ('Initial state: pg2 is primary with TL 3'),
      ('Initial state: pg4 is standby with TL 3');

INSERT INTO public.repl_test (action) VALUES ('Initial state: pg1 is primary with TL - 1');

SELECT * FROM public.repl_test ORDER BY create_datetime DESC;

EOF

docker exec docpg-cls2-pg1 \
    psql -h localhost -U postgres -d dba -c "SELECT * FROM public.repl_test ORDER BY create_datetime DESC;"
```

---

### Step 2 — Stop Primary Cluster

```bash
docker stop docpg-cls2-pg{1,2,3}
```

Verify all three are down:

```bash
docker ps --filter name=docpg-cls2-pg --format "table {{.Names}}\t{{.Status}}"
# ✅ pg1, pg2, pg3 should be absent or show Exited
```

---

### Step 3 — Promote Standby Cluster to Primary

Remove the `standby_cluster` block from the DCS configuration. 
Patroni on `docpg-cls2-pg4` detects this change and promotes PostgreSQL from a streaming standby to a normal read-write primary.
At the same time, provision a permanent physical slot (`standby_cluster_slot`) so that the old primary cluster can securely stream from pg4 when it returns as the new standby.

```bash
# Remove the `standby_cluster` block from the DCS configuration.
  # In real disaster, we don't want wal logs to fill the disk. So NOT creating a physical slot at same time
docker exec docpg-cls2-pg4 \
  patronictl -c /etc/patroni/patroni.yml \
  edit-config docpg-cls2 --force \
  --set "standby_cluster=null" \
  --set "slots.standby_cluster_slot.type=physical"

    :<<'COMMAND_OUTPUT'
    --- 
    +++ 
    @@ -87,10 +87,9 @@
      use_pg_rewind: true
      use_slots: true
    retry_timeout: 10
    +slots:
    -standby_cluster:
    +  standby_cluster_slot:
    -  host: 172.18.0.20
    +    type: physical
    -  port: 5432
    -  primary_slot_name: standby_cluster_slot
    synchronous_mode: true
    synchronous_mode_strict: false
    synchronous_node_count: 1

    Configuration changed
COMMAND_OUTPUT

# Check cluster state again
docker exec docpg-cls2-pg4 \
    patronictl -c /etc/patroni/patroni.yml list

    :<<'COMMAND_OUTPUT'
    + Cluster: docpg-cls2 (7722386313041631699) --+----+-----------+
    | Member         | Host        | Role   | State   | TL | Lag in MB |
    +----------------+-------------+--------+---------+----+-----------+
    | docpg-cls2-pg4 | 172.18.0.24 | Leader | running |  3 |           |
    +----------------+-------------+--------+---------+----+-----------+
COMMAND_OUTPUT
```

---

### Step 4 - Make data entries on new primary cluster during DR situation
```bash
psql -h localhost -U postgres -d dba << 'EOF'
INSERT INTO public.repl_test (action)
VALUES ('During DR situation: Failover. pg4 is promoted to primary with tl 4');

INSERT INTO public.repl_test (action)
VALUES ('During DR situation: Failover. This is written from DR site');

INSERT INTO public.repl_test (action)
VALUES ('During DR situation: Failover. pg1 site is down.');

SELECT * FROM public.repl_test ORDER BY create_datetime DESC limit 10;

EOF
```

---

### Step 5 — Bring Old Primary Cluster Nodes back online

Since **multidc guard** is in place, the patroni service on either of the old primary cluster node will not come online.
This prevents un-expected Timeline increase, or Split-Brain scenario.

```bash
# Start containers if they were stopped in Step 5
docker start docpg-cls2-pg{1..3}

# Due to patroni_multidc_guard, patroni service should stay in "failed state".
  # Check status of patroni service on leader node of old primary
sudo systemctl status patroni

    :<<'COMMAND_OUTPUT'
    ● patroni.service - Patroni 4.0.6 HA PostgreSQL Cluster
        Loaded: loaded (/etc/systemd/system/patroni.service; enabled; preset: disabled)
        Drop-In: /etc/systemd/system/patroni.service.d
                └─multidc-guard.conf
        Active: activating (auto-restart) (Result: exit-code) since Wed 2026-12-23 14:17:19 UTC; 1s ago
          Docs: https://patroni.readthedocs.io
        Process: 936 ExecStartPre=/usr/local/bin/patroni_multidc_guard.sh (code=exited, status=77)
            CPU: 359ms
COMMAND_OUTPUT

# Check multidc-guard logs
sudo tail /var/log/postgresql/multidc-guard.log
    :<<'COMMAND_OUTPUT'
    2026-12-23 14:18:53 [docpg-cls2-pg2] BLOCK: docpg-cls2-pg2 is in the primary cluster config but writer(s) found in other DC: docpg-cls2-pg4
    2026-12-23 14:18:58 [docpg-cls2-pg2] BLOCK: docpg-cls2-pg2 is in the primary cluster config but writer(s) found in other DC: docpg-cls2-pg4
    2026-12-23 14:19:04 [docpg-cls2-pg2] BLOCK: docpg-cls2-pg2 is in the primary cluster config but writer(s) found in other DC: docpg-cls2-pg4
    2026-12-23 14:19:09 [docpg-cls2-pg2] BLOCK: docpg-cls2-pg2 is in the primary cluster config but writer(s) found in other DC: docpg-cls2-pg4
    2026-12-23 14:19:15 [docpg-cls2-pg2] BLOCK: docpg-cls2-pg2 is in the primary cluster config but writer(s) found in other DC: docpg-cls2-pg4
COMMAND_OUTPUT

# Check journalctl
sudo journalctl -u patroni
    :<<'COMMAND_OUTPUT'
Dec 23 14:13:33 docpg-cls2-pg2 systemd[1]: Starting Patroni 4.0.6 HA PostgreSQL Cluster...
Dec 23 14:13:34 docpg-cls2-pg2 patroni_multidc_guard.sh[101]: BLOCK: docpg-cls2-pg2 is in the primary cluster config but writer(s) found in other DC: docpg-cls2-pg4
Dec 23 14:13:34 docpg-cls2-pg2 systemd[1]: patroni.service: Control process exited, code=exited, status=77/NOPERM
Dec 23 14:13:34 docpg-cls2-pg2 systemd[1]: patroni.service: Failed with result 'exit-code'.
Dec 23 14:13:34 docpg-cls2-pg2 systemd[1]: Failed to start Patroni 4.0.6 HA PostgreSQL Cluster.
Dec 23 14:13:39 docpg-cls2-pg2 systemd[1]: patroni.service: Scheduled restart job, restart counter is at 1.
Dec 23 14:13:39 docpg-cls2-pg2 systemd[1]: Stopped Patroni 4.0.6 HA PostgreSQL Cluster.
Dec 23 14:13:39 docpg-cls2-pg2 systemd[1]: Starting Patroni 4.0.6 HA PostgreSQL Cluster...
Dec 23 14:13:39 docpg-cls2-pg2 patroni_multidc_guard.sh[122]: BLOCK: docpg-cls2-pg2 is in the primary cluster config but writer(s) found in other DC: docpg-cls2-pg4
COMMAND_OUTPUT

```

---

### Step 6 - Demote the old primary to Standby Cluster

After this step, old primary would become new standby cluster. Thus, multi dc cluster setup is healthy again.

```bash
# Demote old primary cluster to standby_cluster by modifying patroni config
patronictl -c /etc/patroni/patroni.yml \
  edit-config docpg-cls2 --force \
  --set "standby_cluster.host=docpg-cls2-pg4" \
  --set "standby_cluster.port=5432" \
  --set "standby_cluster.primary_slot_name=standby_cluster_slot" \
  --set "slots.standby_cluster_slot.type=null"

    :<<COMMAND_OUTPUT
    --- 
    +++ 
    @@ -88,9 +88,10 @@
      use_pg_rewind: true
      use_slots: true
    retry_timeout: 10
    -slots:
    -  standby_cluster_slot:
    +standby_cluster:
    -    type: physical
    +  host: docpg-cls2-pg4
    +  port: 5432
    +  primary_slot_name: standby_cluster_slot
    synchronous_mode: true
    synchronous_mode_strict: false
    synchronous_node_count: 1

    Configuration changed
COMMAND_OUTPUT


# Check patroni cluster state
patronictl -c /etc/patroni/patroni.yml list

    :<<COMMAND_OUTPUT
    + Cluster: docpg-cls2 (7722476289741638002) ----+-----------+----+-----------+------------------+
    | Member         | Host        | Role           | State     | TL | Lag in MB | Tags             |
    +----------------+-------------+----------------+-----------+----+-----------+------------------+
    | docpg-cls2-pg1 | 172.18.0.21 | Replica        | streaming |  4 |         0 |                  |
    +----------------+-------------+----------------+-----------+----+-----------+------------------+
    | docpg-cls2-pg2 | 172.18.0.22 | Standby Leader | streaming |  4 |           |                  |
    +----------------+-------------+----------------+-----------+----+-----------+------------------+
    | docpg-cls2-pg3 | 172.18.0.23 | Replica        | streaming |  4 |         0 | nofailover: true |
    |                |             |                |           |    |           | nosync: true     |
    +----------------+-------------+----------------+-----------+----+-----------+------------------+
COMMAND_OUTPUT


# Validate that data from dc2 is coming to dc1 (new standby cluster)
psql -d dba -c "select * from repl_test;"

    :<<COMMAND_OUTPUT
 id |        create_datetime        |                               action                               
----+-------------------------------+--------------------------------------------------------------------
  1 | 2026-12-23 14:05:12.324656+00 | Initial state: pg1 is primary with TL - 1
 34 | 2026-12-23 14:09:44.511535+00 | initial state: pg2 is primary with TL 3
 67 | 2026-12-23 14:12:47.140243+00 | During DR situation: Writing on pg4 with TL 4. dc1 nodes are down.
(3 rows)
COMMAND_OUTPUT

```



