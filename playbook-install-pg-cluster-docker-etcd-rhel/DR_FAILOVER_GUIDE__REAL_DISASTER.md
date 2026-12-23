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
    patronictl -c /etc/patroni/patroni.yml show-config docpg-cls2-dc2 | grep -A5 standby_cluster
echo "=== Standby Cluster (docpg-cls2-pg4) ==="
docker exec docpg-cls2-pg4 \
    patronictl -c /etc/patroni/patroni.yml show-config docpg-cls2-dc2 | grep -A5 standby_cluster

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
    patronictl -c /etc/patroni/patroni.yml show-config docpg-cls2-dc2 | grep -A5 standby_cluster
echo "=== Standby Cluster (docpg-cls2-pg4) ==="
docker exec docpg-cls2-pg4 \
    patronictl -c /etc/patroni/patroni.yml show-config docpg-cls2-dc2 | grep -A5 standby_cluster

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
+ Cluster: docpg-cls2-dc1 (7649716325149331488) --+-----------+----+-----------+------------------+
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
+ Cluster: docpg-cls2-dc2 (7649716325149331488) ----+-----------+----+-----------+------------------+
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
VALUES ('Initial state: pg1 is primary'),
      ('Initial state: pg4 is standby');

INSERT INTO public.repl_test (action) VALUES ('Initial state: pg1 is primary with TL - 4');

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
  edit-config docpg-cls2-dc2 --force \
  --set "standby_cluster=null" \
  --set "slots.standby_cluster_slot.type=physical"

# Check cluster state again
docker exec docpg-cls2-pg4 \
    patronictl -c /etc/patroni/patroni.yml list
```

> Output -
```
|------------$ docker exec docpg-cls2-pg4 \
  patronictl -c /etc/patroni/patroni.yml \
  edit-config docpg-cls2-dc2 --force \
  --set "standby_cluster=null"

--- 
+++ 
@@ -75,10 +75,6 @@
   use_pg_rewind: true
   use_slots: true
 retry_timeout: 10
-standby_cluster:
-  host: 172.18.0.20
-  port: 5432
-  primary_slot_name: standby_cluster_slot
 synchronous_mode: true
 synchronous_mode_strict: false
 synchronous_node_count: 1
Configuration changed


|------------$ docker exec docpg-cls2-pg4 \
  patronictl -c /etc/patroni/patroni.yml \
  edit-config docpg-cls2-dc2 --force \
  --set "slots.standby_cluster_slot.type=physical"

--- 
+++ 
@@ -75,6 +75,9 @@
   use_pg_rewind: true
   use_slots: true
 retry_timeout: 10
+slots:
+  standby_cluster_slot:
+    type: physical
 synchronous_mode: true
 synchronous_mode_strict: false
 synchronous_node_count: 1
Configuration changed


|------------$ docker exec docpg-cls2-pg4 \
    patronictl -c /etc/patroni/patroni.yml list
+ Cluster: docpg-cls2-dc2 (7649716325149331488) --+-----------+----+-----------+------------------+
| Member         | Host        | Role         | State     | TL | Lag in MB | Tags             |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg4 | 172.18.0.24 | Leader       | running   |  3 |           |                  |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg5 | 172.18.0.25 | Sync Standby | streaming |  3 |         0 |                  |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg6 | 172.18.0.26 | Replica      | streaming |  3 |         0 | nofailover: true |
|                |             |              |           |    |           | nosync: true     |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
```

---

### Step 4 - Make data entries on new primary cluster during DR situation
```bash
psql -h localhost -U postgres -d dba << 'EOF'
INSERT INTO public.repl_test (action)
VALUES ('During DR situation: Failover. pg4 is promoted to primary');

INSERT INTO public.repl_test (action)
VALUES ('During DR situation: Failover. This is written from DR site');

INSERT INTO public.repl_test (action)
VALUES ('During DR situation: Failover. pg1 site is down.');

SELECT * FROM public.repl_test ORDER BY create_datetime DESC limit 10;

EOF
```

> Output

```
root@docpg-cls2-pg4:/# psql -h localhost -U postgres -d dba << 'EOF'
INSERT INTO public.repl_test (action)
VALUES ('During DR situation: pg4 is primary'),
      ('During DR situation: This is written from DR site');

SELECT * FROM public.repl_test ORDER BY create_datetime DESC limit 10;

EOF

INSERT 0 2
        create_datetime        |                      action                       
-------------------------------+---------------------------------------------------
 2026-06-10 05:49:01.959929+00 | During DR situation: pg4 is primary
 2026-06-10 05:49:01.959929+00 | During DR situation: This is written from DR site
 2026-06-10 05:38:03.774701+00 | Initial state: pg1 is primary
(3 rows)
```

---

### Step 5 - For single member primary cluster, `Add new replicas` in cluster as we don't know how long the Disaster will last

```
# Build new containers for new replicas
ansible-playbook playbook-setup-standby-cluster-containers.yml 2>&1 | tee logs/playbook-setup-standby-cluster-containers.yml.log

# Check containers that are online
docker ps --filter name=docpg-cls2-pg --format "table {{.Names}}\t{{.Status}}"

# Add standby cluster replicas (default):
ansible-playbook playbook-add-replicas.yml --vault-password-file=vault-pass 2>&1 \
    | tee logs/playbook-add-replicas.yml.log

# DO NOT RUN THIS: Add primary cluster replicas:
ansible-playbook playbook-add-replicas.yml --vault-password-file=vault-pass \
  -e host_group_for_new_replica=primary_cluster 2>&1 | tee logs/playbook-add-replicas.log
```

---

### Step 6 — Bring Old Primary Cluster Back Up

Start the old primary cluster containers and Patroni. Because the old cluster's etcd DCS still
holds the previous leader state and has **no `standby_cluster` config yet**, Patroni will elect
a leader among pg1/pg2/pg3. This is expected — the cluster comes up momentarily as a standalone
(non-standby) primary. **Do not allow application writes to it.** The standby config is applied
in Next Step.

```bash
# Start containers if they were stopped in Step 5
docker start docpg-cls2-pg1 docpg-cls2-pg2 docpg-cls2-pg3

```

> **⚠️ Do not allow application traffic to this cluster.**
> It holds a stale copy of data and will be demoted to standby in the next steps.

---

### Step 7 — Set old primary cluster into maintenance mode

```bash
# Set to maintenance mode
docker exec docpg-cls2-pg1 patronictl -c /etc/patroni/patroni.yml pause --wait docpg-cls2-dc1

# Verify maintenance mode
docker exec docpg-cls2-pg1 patronictl -c /etc/patroni/patroni.yml list
```

> Output -

```
root@docpg-cls2-pg1:/# 
root@docpg-cls2-pg1:/# patronictl list

+ Cluster: docpg-cls2-dc1 (7649716325149331488) --+-----------+----+-----------+------------------+
| Member         | Host        | Role         | State     | TL | Lag in MB | Tags             |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg1 | 172.18.0.21 | Leader       | running   |  3 |           |                  |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg2 | 172.18.0.22 | Sync Standby | streaming |  3 |         0 |                  |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg3 | 172.18.0.23 | Replica      | streaming |  3 |         0 | nofailover: true |
|                |             |              |           |    |           | nosync: true     |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
 Maintenance mode: on
```

> [!NOTE] We can notice that old primary cluster is in `maintenance mode`. Has a `Leader` and one Timeline higher than new primary cluster.

---

### Step 8 — Add `standby_cluster` Config to Old Primary Cluster

Write the `standby_cluster` block into the old cluster's DCS, pointing it at pg4. 
Patroni propagates this to all members automatically.

The old primary cluster will connect to the new primary (pg4) and stream using the **`standby_cluster_slot`** (which we permanently provisioned in pg4's DCS back in Step 6).

```bash
# Update cluster 
docker exec docpg-cls2-pg1 \
  patronictl -c /etc/patroni/patroni.yml \
  edit-config docpg-cls2-dc1 --force \
  --set "standby_cluster.host=docpg-cls2-pg4" \
  --set "standby_cluster.port=5432" \
  --set "standby_cluster.primary_slot_name=standby_cluster_slot" \
  --set "slots.standby_cluster_slot.type=null"

# Verify maintenance mode
docker exec docpg-cls2-pg1 patronictl -c /etc/patroni/patroni.yml list
```

> Output -
```
|------------$ docker exec docpg-cls2-pg1 \
  patronictl -c /etc/patroni/patroni.yml \
  edit-config docpg-cls2-dc1 --force \
  --set "standby_cluster.host=docpg-cls2-pg4" \
  --set "standby_cluster.port=5432" \
  --set "standby_cluster.primary_slot_name=standby_cluster_slot" \
  --set "slots.standby_cluster_slot.type=null"

--- 
+++ 
@@ -76,9 +76,10 @@
   use_pg_rewind: true
   use_slots: true
 retry_timeout: 10
-slots:
-  standby_cluster_slot:
-    type: physical
+standby_cluster:
+  host: docpg-cls2-pg4
+  port: 5432
+  primary_slot_name: standby_cluster_slot
 synchronous_mode: true
 synchronous_mode_strict: false
 synchronous_node_count: 1
Configuration changed


root@docpg-cls2-pg1:/# patronictl -c /etc/patroni/patroni.yml list
+ Cluster: docpg-cls2-dc1 (7650002457948901374) ----+-----------+----+-----------+------------------+
| Member         | Host        | Role           | State     | TL | Lag in MB | Tags             |
+----------------+-------------+----------------+-----------+----+-----------+------------------+
| docpg-cls2-pg1 | 172.18.0.21 | Standby Leader | running   | 11 |           |                  |
+----------------+-------------+----------------+-----------+----+-----------+------------------+
| docpg-cls2-pg2 | 172.18.0.22 | Replica        | streaming | 11 |         0 |                  |
+----------------+-------------+----------------+-----------+----+-----------+------------------+
| docpg-cls2-pg3 | 172.18.0.23 | Replica        | streaming | 11 |         0 | nofailover: true |
|                |             |                |           |    |           | nosync: true     |
+----------------+-------------+----------------+-----------+----+-----------+------------------+

root@docpg-cls2-pg4:/# patronictl -c /etc/patroni/patroni.yml list
+ Cluster: docpg-cls2-dc2 (7650002457948901374) ------+----+-----------+
| Member         | Host        | Role   | State   | TL | Lag in MB |
+----------------+-------------+--------+---------+----+-----------+
| docpg-cls2-pg4 | 172.18.0.24 | Leader | running | 10 |           |
+----------------+-------------+--------+---------+----+-----------+
```

> [!CRITICAL] We can see from above output that old primary cluster timeline is greater than new primary cluster timeline.

---

### Step 9A - If `Timeline` issue is present (old primary TL > new primary TL), then First solution is to add another node on new primary cluster, and then increment timeline by failover

Here in this example, we added another node `docpg-cls2-pg5` in the dr cluster.

```
# **** Run 01
patronictl -c /etc/patroni/patroni.yml failover --candidate docpg-cls2-pg5 --force
sleep 15
patronictl -c /etc/patroni/patroni.yml failover --candidate docpg-cls2-pg4 --force

# **** Run 02
patronictl -c /etc/patroni/patroni.yml failover --candidate docpg-cls2-pg5 --force
sleep 15
patronictl -c /etc/patroni/patroni.yml failover --candidate docpg-cls2-pg4 --force

```

### Step 9B - If `Timeline` issue is present (old primary TL > new primary TL), then second solution is use `pg_rewind` to fix the issue

Use this when the new primary cluster cannot be bumped (e.g. only pg4 is running), or when the Step 9A failovers are not an option.
Run it on each old-primary node that is still on the higher timeline, starting with the standby leader, one node at a time.

**Step 9B.1 - Prerequisites (check once)**

```bash
docker exec docpg-cls2-pg4 psql -U postgres -tAc "SHOW wal_log_hints"
docker exec docpg-cls2-pg4 psql -U postgres -tAc "SHOW data_checksums"

docker exec docpg-cls2-pg2 pg_rewind --version

for n in {1..4}; do
  echo "== docpg-cls2-pg$n =="
  docker exec docpg-cls2-pg$n sh -c 'ls -l /usr/lib/postgresql/*/bin/pg_rewind /usr/pgsql-*/bin/pg_rewind 2>/dev/null'
done
```

At least one of `wal_log_hints` / `data_checksums` must be `on` on the source and the target. Both binaries must be the same version. If not, use the reinit path instead.

**Step 9B.2 - Back up the old primary node**

Take a pgBackRest backup of the node, or `pg_dump` any data written after the fork point that must be kept. `pg_rewind` discards those writes.

```bash
Replace <timestamp_just_before_old_primary_came_online> with the real value, for example '2026-12-20 14:00:00+00'. Use the same timezone as the column, or include the offset.

Export the filtered rows to CSV

docker exec docpg-cls2-pg1 psql -U postgres -d dba -c \
  "\copy (SELECT * FROM public.repl_test WHERE create_datetime >= '<timestamp_just_before_old_primary_came_online>' ORDER BY create_datetime) TO STDOUT WITH (FORMAT csv, HEADER)" \
  > /root/repl_test_divergent_$(date +%F).csv

Record the row count and timeline for the record

docker exec docpg-cls2-pg1 psql -U postgres -d dba -tAc \
  "SELECT count(*) FROM public.repl_test WHERE create_datetime >= '<timestamp_just_before_old_primary_came_online>'"

docker exec docpg-cls2-pg1 psql -U postgres -tAc "SELECT timeline_id FROM pg_control_checkpoint()"

Check that the count matches the number of lines in the CSV minus the header.

Optional: full-table custom-format dump as a safety net

docker exec docpg-cls2-pg1 pg_dump -U postgres -d dba -t public.repl_test -Fc \
  > /root/repl_test_full_$(date +%F).dump

Restoring the rows later

Load the CSV into a scratch table so you can compare or merge it with dc2 without touching repl_test:

CREATE TABLE public.repl_test_divergent (LIKE public.repl_test);
\copy public.repl_test_divergent FROM '/root/repl_test_divergent_<date>.csv' WITH (FORMAT csv, HEADER)
```

**Step 9B.3 - Stop the postgres(+patroni) on all old primary cluster nodes cleanly**

```bash
# connect to container as postgres user, and stop postgres
for n in {1..3}; do
  echo "== docpg-cls2-pg$n =="
  docker exec -u postgres docpg-cls2-pg$n sh -c \
    'PGDATA="/var/lib/pgsql/16/data"; PGBIN="/usr/pgsql-16/bin"; "$PGBIN/pg_ctl" -D "$PGDATA" stop -m fast -w'
done

# connect to container and stop patroni
for n in {1..3}; do
  echo "== docpg-cls2-pg$n =="
  docker exec docpg-cls2-pg$n sh -c 'systemctl stop patroni'
done

# this should show all patroni members in stopped state
docker exec -u postgres docpg-cls2-pg2 sh -c "patronictl -c /etc/patroni/patroni.yml list"

```

Stopping the container stops Patroni and PostgreSQL together, so Patroni does not restart PostgreSQL during the rewind.

**Step 9B.4 - Run pg_rewind against the stopped data directory**

Use a one-off container with the same image and the node's data volume. Replace the placeholders with the values from the `docker inspect` output and the superuser password from the vault:

```bash
# connect to old cluster leader - docpg-cls2-pg2
ssh ansible@docpg-cls2-pg2
sudo su - postgres

export PGPASSWORD='<superuser-password>'

export PGDATA="/var/lib/pgsql/16/data"
export PGBIN="/usr/pgsql-16/bin"
export REPL_SOURCE_SRV="docpg-cls2-pg4"

$PGBIN/pg_rewind --target-pgdata=$PGDATA \
  --source-server="host=$REPL_SOURCE_SRV port=5432 user=postgres dbname=postgres" \
  --progress

    pg_rewind: connected to server
    pg_rewind: servers diverged at WAL location 0/13000000 on timeline 6
    pg_rewind: rewinding from last common checkpoint at 0/1200BBC0 on timeline 6
    pg_rewind: reading source file list
    pg_rewind: reading target file list
    pg_rewind: reading WAL in target
    pg_rewind: need to copy 325 MB (total source directory size is 350 MB)
    332829/332829 kB (100%) copied
    pg_rewind: creating backup label and updating control file
    pg_rewind: syncing target data directory
    pg_rewind: Done!



# connect to "other" nodes of old primary cluster, and run pg_rewind
for n in {1,3}; do
  echo "== docpg-cls2-pg$n =="
  docker exec -u postgres docpg-cls2-pg$n bash -c \
    'REPL_SOURCE_SRV="docpg-cls2-pg4"; PGDATA="/var/lib/pgsql/16/data"; PGBIN="/usr/pgsql-16/bin"; $PGBIN/pg_rewind --target-pgdata=$PGDATA --source-server="host=$REPL_SOURCE_SRV port=5432 user=postgres dbname=postgres" --progress'
done

    == docpg-cls2-pg1 ==
    pg_rewind: connected to server
    pg_rewind: servers diverged at WAL location 0/13000000 on timeline 6
    pg_rewind: rewinding from last common checkpoint at 0/1200BBC0 on timeline 6
    pg_rewind: reading source file list
    pg_rewind: reading target file list
    pg_rewind: reading WAL in target
    pg_rewind: need to copy 325 MB (total source directory size is 350 MB)
        0/332829 kB (0%) copied
    332829/332829 kB (100%) copied
    pg_rewind: creating backup label and updating control file
    pg_rewind: syncing target data directory
    pg_rewind: Done!
    == docpg-cls2-pg3 ==
    pg_rewind: connected to server
    pg_rewind: servers diverged at WAL location 0/13000000 on timeline 6
    pg_rewind: rewinding from last common checkpoint at 0/1200BBC0 on timeline 6
    pg_rewind: reading source file list
    pg_rewind: reading target file list
    pg_rewind: reading WAL in target
    pg_rewind: need to copy 325 MB (total source directory size is 350 MB)
        0/332829 kB (0%) copied
    311100/332829 kB (93%) copied
    332829/332829 kB (100%) copied
    pg_rewind: creating backup label and updating control file
    pg_rewind: syncing target data directory
    pg_rewind: Done!
```

If `pg_rewind` reports missing WAL, add `--restore-target-wal` (pgBackRest holds the archive). If it fails with `could not find common ancestor`, stop and reinitialize the node instead: `patronictl -c /etc/patroni/patroni.yml reinit docpg-cls2-dc1 docpg-cls2-pg1 --force`, after the backup in Step 9B.2.

**Step 9B.5 - Reset Timeline in patroni config to avoid recovery issues when cluster is resumed

```bash
# on pg1, stop Patroni first so it doesn't restart PostgreSQL underneath you
sudo systemctl stop patroni

sudo -u postgres /usr/pgsql-16/bin/pg_ctl -D /var/lib/pgsql/16/data \
  -o "-c recovery_target_timeline=6" \
  -l /var/lib/pgsql/16/data/pg_ctl_start.log -w -t 120 start

Then confirm it came up on TL 6 and is streaming from pg4:

sudo -u postgres psql -tAc "SHOW recovery_target_timeline"
sudo -u postgres psql -tAc "SELECT pg_is_in_recovery()"
sudo -u postgres psql -tAc "SELECT timeline_id FROM pg_control_checkpoint()"
sudo -u postgres psql -tAc "SELECT status, sender_host FROM pg_stat_wal_receiver"

Expect 6, t, 6, and streaming from docpg-cls2-pg4.



# Originally
  recovery_conf:
    restore_command: "pgbackrest --stanza=docpg-cls2 archive-get %f %p"
# After setting
  recovery_conf:
    restore_command: "pgbackrest --stanza=docpg-cls2 archive-get %f %p"
    recovery_target_timeline: "6"


# back patroni.yml file
ansible all -b -m shell -a 'cp -p /etc/patroni/patroni.yml /etc/patroni/patroni.yml.bak.$(date +%F-%H%M)'
or
ansible all -b -m copy -a "src=/etc/patroni/patroni.yml dest=/etc/patroni/patroni.yml.bak.$(date +%F-%H%M) remote_src=yes mode=preserve"

# check existing settings
ansible primary_cluster -b -m shell -a 'grep -A 5 "recovery_conf:" /etc/patroni/patroni.yml'

# DO-NOT-APPLY If not needed. Remove "recovery_target_timeline" setting
ansible primary_cluster -b -m ansible.builtin.lineinfile -a 'path=/etc/patroni/patroni.yml regexp="^\s*recovery_target_timeline:" state=absent'

# Add recovery_target_timeline: "6" to patroni.yml
ansible primary_cluster -b -m shell -a "sed -i '/restore_command:/a\    recovery_target_timeline: \"6\"' /etc/patroni/patroni.yml"

#  Verify the recovery_conf section in patroni.yml
ansible primary_cluster -b -m shell -a 'grep -A 5 "recovery_conf:" /etc/patroni/patroni.yml'
    docpg-cls2-pg3 | CHANGED | rc=0 >>
      recovery_conf:
        restore_command: "pgbackrest --stanza=docpg-cls2 archive-get %f %p"
        recovery_target_timeline: "6"
    docpg-cls2-pg2 | CHANGED | rc=0 >>
      recovery_conf:
        restore_command: "pgbackrest --stanza=docpg-cls2 archive-get %f %p"
        recovery_target_timeline: "6"
    docpg-cls2-pg1 | CHANGED | rc=0 >>
      recovery_conf:
        restore_command: "pgbackrest --stanza=docpg-cls2 archive-get %f %p"
        recovery_target_timeline: "6"

# Reload the Patroni configuration on docpg-cls2-dc1 cluster for all members. Right now, it should show "latest" as cluster is in maintenance mode
ansible primary_cluster -b --become-user postgres -m shell -a "/usr/local/bin/patronictl -c /etc/patroni/patroni.yml reload docpg-cls2-dc1 --force"

# Verify the setting applied to postgresql.conf
ansible primary_cluster -b --become-user postgres -m shell -a 'PGDATA="/var/lib/pgsql/16/data"; grep recovery_target_timeline $PGDATA/postgresql.conf'
    docpg-cls2-pg3 | CHANGED | rc=0 >>
    recovery_target_timeline = 'latest'
    docpg-cls2-pg1 | CHANGED | rc=0 >>
    recovery_target_timeline = 'latest'
    docpg-cls2-pg2 | CHANGED | rc=0 >>
    recovery_target_timeline = 'latest'

# Expected after everything is solved.
recovery_target_timeline = '6'
```

**Step 9B.6 - Start the standby leader node postgres first, then other nodes and verify**

```bash
# connect to container and start patroni. PostgreSQL will still be in stopped state.
for n in {1..3}; do
  echo "== docpg-cls2-pg$n =="
  docker exec docpg-cls2-pg$n sh -c 'systemctl start patroni'
done

# start postgres on old primary "leader"
ssh ansible@docpg-cls2-pg2
sudo su - postgres

# check patroni cluster state. since patroni is started, but cluster is in maintenance mode, all members would show "stopped" state.
patronictl -c /etc/patroni/patroni.yml list

# start postgres
PGDATA="/var/lib/pgsql/16/data"; PGBIN="/usr/pgsql-16/bin"; "$PGBIN/pg_ctl" -D "$PGDATA" -w -t 120 start
    waiting for server to start....'2026-12-23 04:39:23 UTC [42325-1]  LOG:  redirecting log output to logging collector process
    '2026-12-23 04:39:23 UTC [42325-2]  HINT:  Future log output will appear in directory "/var/log/postgresql".
    done
    server started

# check postgres status
PGDATA="/var/lib/pgsql/16/data"; PGBIN="/usr/pgsql-16/bin"; "$PGBIN/pg_ctl" -D "$PGDATA" status
    pg_ctl: server is running (PID: 42325)
    /usr/pgsql-16/bin/postgres "-D" "/var/lib/pgsql/16/data"

# read postgres log in case of failure
ls -l /var/log/postgresql/*

# check patroni cluster state. since postgres is now started on standby leader, standby leader would show correct "Role", "Stat" & "TL" matching to new primary leader
patronictl -c /etc/patroni/patroni.yml list
    + Cluster: docpg-cls2-dc1 (7722097393636114308) ----+---------+----+-----------+------------------+
    | Member         | Host        | Role           | State   | TL | Lag in MB | Tags             |
    +----------------+-------------+----------------+---------+----+-----------+------------------+
    | docpg-cls2-pg1 | 172.18.0.21 | Replica        | stopped |    |   unknown |                  |
    +----------------+-------------+----------------+---------+----+-----------+------------------+
    | docpg-cls2-pg2 | 172.18.0.22 | Standby Leader | running |  6 |           |                  |
    +----------------+-------------+----------------+---------+----+-----------+------------------+
    | docpg-cls2-pg3 | 172.18.0.23 | Replica        | stopped |    |   unknown | nofailover: true |
    |                |             |                |         |    |           | nosync: true     |
    +----------------+-------------+----------------+---------+----+-----------+------------------+
    Maintenance mode: on

# execute queries
psql -U postgres -tAc "SELECT pg_is_in_recovery()"
psql -U postgres -tAc "SELECT timeline_id FROM pg_control_checkpoint()"
psql -U postgres -tAc "SELECT status, sender_host FROM pg_stat_wal_receiver"

# start postgres on non-leader nodes as well for old primary cluster
for n in {1,3}; do
  echo "== docpg-cls2-pg$n =="
  docker exec -u postgres docpg-cls2-pg$n sh -c \
    'PGDATA="/var/lib/pgsql/16/data"; PGBIN="/usr/pgsql-16/bin"; "$PGBIN/pg_ctl" -D "$PGDATA" -w -t 120 start'
done
    == docpg-cls2-pg1 ==
    waiting for server to start....'2026-12-23 04:43:24 UTC [42494-1]  LOG:  redirecting log output to logging collector process
    '2026-12-23 04:43:24 UTC [42494-2]  HINT:  Future log output will appear in directory "/var/log/postgresql".
    done
    server started
    == docpg-cls2-pg3 ==
    waiting for server to start....'2026-12-23 04:43:26 UTC [42206-1]  LOG:  redirecting log output to logging collector process
    '2026-12-23 04:43:26 UTC [42206-2]  HINT:  Future log output will appear in directory "/var/log/postgresql".
    done
    server started

# check patroni cluster state. since postgres is now started on all nodes, all cluster members would show correct "Role", "Stat" & "TL" matching to new primary leader
patronictl -c /etc/patroni/patroni.yml list
    + Cluster: docpg-cls2-dc1 (7722097393636114308) ----+---------+----+-----------+------------------+
    | Member         | Host        | Role           | State   | TL | Lag in MB | Tags             |
    +----------------+-------------+----------------+---------+----+-----------+------------------+
    | docpg-cls2-pg1 | 172.18.0.21 | Replica        | running |  6 |         0 |                  |
    +----------------+-------------+----------------+---------+----+-----------+------------------+
    | docpg-cls2-pg2 | 172.18.0.22 | Standby Leader | running |  6 |           |                  |
    +----------------+-------------+----------------+---------+----+-----------+------------------+
    | docpg-cls2-pg3 | 172.18.0.23 | Replica        | running |  6 |         0 | nofailover: true |
    |                |             |                |         |    |           | nosync: true     |
    +----------------+-------------+----------------+---------+----+-----------+------------------+
    Maintenance mode: on

# since TL has got corrected, resume cluster, that is, take it out of maintenace
patronictl -c /etc/patroni/patroni.yml resume --wait docpg-cls2-dc1
    'resume' request sent, waiting until it is recognized by all nodes
    Success: cluster management is resumed

# since old cluster has been resumed, all nodes should show health.
patronictl -c /etc/patroni/patroni.yml list
    + Cluster: docpg-cls2-dc1 (7722097393636114308) ----+--------------+----+-----------+------------------+
    | Member         | Host        | Role           | State        | TL | Lag in MB | Tags             |
    +----------------+-------------+----------------+--------------+----+-----------+------------------+
    | docpg-cls2-pg1 | 172.18.0.21 | Replica        | start failed |    |   unknown |                  |
    +----------------+-------------+----------------+--------------+----+-----------+------------------+
    | docpg-cls2-pg2 | 172.18.0.22 | Standby Leader | starting     |    |           |                  |
    +----------------+-------------+----------------+--------------+----+-----------+------------------+
    | docpg-cls2-pg3 | 172.18.0.23 | Replica        | start failed |    |   unknown | nofailover: true |
    |                |             |                |              |    |           | nosync: true     |
    +----------------+-------------+----------------+--------------+----+-----------+------------------+


```

The node should come up as a standby on the new primary's timeline, streaming from pg4 with near-zero lag. Patroni regenerates the standby configuration on start.

**Step 9B.6 - Repeat for the other old-primary nodes**

Repeat Steps 9B.3 to 9B.5 for pg2 and pg3 until every node shows the same timeline as pg4.

```bash
docker exec docpg-cls2-pg1 psql -U postgres -tAc "SELECT pg_is_in_recovery()"
docker exec docpg-cls2-pg1 psql -U postgres -tAc "SELECT timeline_id FROM pg_control_checkpoint()"
```

The first should return `t`. The second should match pg4's timeline.

---

### Step 10 - If old primary (pg1/pg2/pg3) got demoted to standby, and new primary got higher timeline, then take it out of `maintenance` mode

```bash
echo "=== Resume old primary cluster (pg1/pg2/pg3) ==="
docker exec docpg-cls2-pg1 \
  patronictl -c /etc/patroni/patroni.yml resume --wait docpg-cls2-dc1

# Check the cluster(s) state
echo "=== Check new primary cluster (pg4) ==="
docker exec docpg-cls2-pg4 patronictl -c /etc/patroni/patroni.yml list
echo "=== Check new standby cluster (pg1/pg2/pg3) ==="
docker exec docpg-cls2-pg1 patronictl -c /etc/patroni/patroni.yml list
```

> Output -

```
root@docpg-cls2-pg1:/# patronictl -c /etc/patroni/patroni.yml resume --wait docpg-cls2-dc1

'resume' request sent, waiting until it is recognized by all nodes
Success: cluster management is resumed
root@docpg-cls2-pg1:/# 


|------------$ echo "=== Check new primary cluster (pg4) ==="
docker exec docpg-cls2-pg4 patronictl -c /etc/patroni/patroni.yml list
echo "=== Check new standby cluster (pg1/pg2/pg3) ==="
docker exec docpg-cls2-pg1 patronictl -c /etc/patroni/patroni.yml list

=== Check new primary cluster (pg4) ===
+ Cluster: docpg-cls2-dc2 (7649716325149331488) --+-----------+----+-----------+------------------+
| Member         | Host        | Role         | State     | TL | Lag in MB | Tags             |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg4 | 172.18.0.24 | Leader       | running   |  7 |           |                  |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg5 | 172.18.0.25 | Sync Standby | streaming |  7 |         0 |                  |
+----------------+-------------+--------------+-----------+----+-----------+------------------+
| docpg-cls2-pg6 | 172.18.0.26 | Replica      | streaming |  7 |         0 | nofailover: true |
|                |             |              |           |    |           | nosync: true     |
+----------------+-------------+--------------+-----------+----+-----------+------------------+

=== Check new standby cluster (pg1/pg2/pg3) ===
+ Cluster: docpg-cls2-dc1 (7649716325149331488) ---------+----+-----------+------------------+
| Member         | Host        | Role    | State     | TL | Lag in MB | Tags             |
+----------------+-------------+---------+-----------+----+-----------+------------------+
| docpg-cls2-pg1 | 172.18.0.21 | Replica | stopped   |    |   unknown |                  |
+----------------+-------------+---------+-----------+----+-----------+------------------+
| docpg-cls2-pg2 | 172.18.0.22 | Replica | stopped   |    |   unknown |                  |
+----------------+-------------+---------+-----------+----+-----------+------------------+
| docpg-cls2-pg3 | 172.18.0.23 | Replica | streaming |  7 |         0 | nofailover: true |
|                |             |         |           |    |           | nosync: true     |
+----------------+-------------+---------+-----------+----+-----------+------------------+
```

---

### Step 12 - Make data entries on new primary cluster after old primary cluster has joined as new standby cluster
```bash
psql -h localhost -U postgres -d dba << 'EOF'
INSERT INTO public.repl_test (action)
VALUES ('During DR situation: pg1 cluster has joined as new standby cluster');

SELECT * FROM public.repl_test ORDER BY create_datetime DESC limit 10;

EOF
```

> Output

```
root@docpg-cls2-pg4:/# psql -h localhost -U postgres -d dba << 'EOF'
INSERT INTO public.repl_test (action)
VALUES ('During DR situation: pg1 cluster has joined as new standby cluster');

SELECT * FROM public.repl_test ORDER BY create_datetime DESC limit 10;

EOF

INSERT 0 1
        create_datetime        |                               action                               
-------------------------------+--------------------------------------------------------------------
 2026-06-10 06:25:19.277654+00 | During DR situation: pg1 cluster has joined as new standby cluster
 2026-06-10 05:49:01.959929+00 | During DR situation: pg4 is primary
 2026-06-10 05:49:01.959929+00 | During DR situation: This is written from DR site
 2026-06-10 05:38:03.774701+00 | Initial state: pg1 is primary
(4 rows)
```

---

### Failback to old primary cluster

```bash
psql -h localhost -U postgres -d dba << 'EOF'
INSERT INTO public.repl_test (action)
VALUES ('During DR situation: Failback. pg1 is promoted to primary');

INSERT INTO public.repl_test (action)
VALUES ('During DR situation: Failback. This is written from primary site');

INSERT INTO public.repl_test (action)
VALUES ('During DR situation: Failback. pg4 site is down.');

SELECT * FROM public.repl_test ORDER BY create_datetime DESC limit 10;

EOF
```

