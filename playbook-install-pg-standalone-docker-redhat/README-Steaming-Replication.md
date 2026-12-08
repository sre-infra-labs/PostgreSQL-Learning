# Streaming Replication: primary → standby (manual)

This is a manual procedure. It does **not** change the Ansible playbooks.

All pgBackRest steps (repo mount, repo path, stanza, config file, archive and restore commands, standby restore) are in [Setup-Configuration/config-steps/09-pgbackrest.md](../Setup-Configuration/config-steps/09-pgbackrest.md). This file refers to those sections and does not repeat them.

## Placeholders

| Placeholder | Meaning | Example |
| ----------- | ------- | ------- |
| `<primary-host>` | Host name of the primary container. It is also the pgBackRest stanza name. | `centos-pg1` |
| `<standby-host>` | Host name of the standby container | `centos-pg2` |
| `<replicator-password>` | Password of the replication role | (choose one, keep it out of git) |
| `<standby-ip-range>` | Subnet the standby connects from | `172.18.0.0/16` (lab-network) |
| `<primary-data-dir>` | Data directory on both nodes | `/var/lib/pgsql/16/data` |

Where to run each block:

- **Container shell**: `docker exec -it <container> bash`, then `root` for `systemctl` and file edits, `su -s /bin/sh postgres` for `psql` and `pg_rewind`.

## 1. Prerequisites

- Repo share on both nodes: **09-pgbackrest.md section 9.5** (method 2). The share is authenticated, so each container needs the `/etc/pgbackrest-smb.cred` credentials file from section 9.5.2 and the mount from section 9.5.3. Guest access is not used.
- pgBackRest `[global]` block on both nodes: **section 9.3**.
- Primary backup and stanza on the shared repo: **09-pgbackrest.md section 9.9.2**.
- `data_checksums` on (needed by `pg_rewind` without `wal_log_hints`).

## 2. Primary: replication role

Run on `<primary-host>`, as `postgres`:

```sql
CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD '<replicator-password>';
```

## 3. Primary: pg_hba.conf entry

Add a replication line for the standby, before the generic `host all all` lines. Run on `<primary-host>`, then reload:

```text
host    replication     replicator      <standby-ip-range>      scram-sha-256
```

```sql
SELECT pg_reload_conf();
```

## 4. Both nodes: replication settings in `conf.d`

The playbook writes `conf.d/dba.conf` and resets `postgresql.auto.conf`. Put the replication settings in a separate file that the playbook does not write, for example `conf.d/90-replication.conf`. Files are read in name order, so `90-…` wins over `dba.conf`.

Contents (PostgreSQL settings only; archive and restore commands are in section 9.9.1 of the pgBackRest doc):

```conf
wal_level = replica
hot_standby = on
max_wal_senders = 10
max_replication_slots = 10
wal_keep_size = 1GB
```

Then restart PostgreSQL on `<primary-host>` (`systemctl restart postgresql`).

The `archive_command` and `restore_command` must use the **primary's stanza** on both nodes. Set them as described in **09-pgbackrest.md section 9.9.1**, in the same `conf.d/90-replication.conf` file, so they override the `dba.conf` values the playbook writes.

## 5. Standby: build from the primary's backup

1. Stop PostgreSQL and empty the data directory on `<standby-host>` only. Confirm the host first.
2. Restore as a standby with the pgBackRest command in **09-pgbackrest.md section 9.10.1**, using `<primary-host>` as the stanza.
3. Set the connection to the primary in `conf.d/90-replication.conf` on `<standby-host>`:

   ```conf
   primary_conninfo = 'host=<primary-host> port=5432 user=replicator application_name=<standby-host>'
   ```

4. Store the replication password for the `postgres` user on `<standby-host>` in `~/.pgpass`:

   ```text
   <primary-host>:5432:*:replicator:<replicator-password>
   ```

   The file must be mode `0600`.
5. Start PostgreSQL on `<standby-host>`.

## 6. Verify

On `<primary-host>`:

```sql
SELECT application_name, client_addr, state, sync_state FROM pg_stat_replication;
```

On `<standby-host>`:

```sql
SELECT pg_is_in_recovery();                          -- t
SELECT status, sender_host FROM pg_stat_wal_receiver;
```

Write on the primary and read on the standby:

```sql
-- <primary-host>
CREATE TABLE IF NOT EXISTS repl_check (id int, note text);
INSERT INTO repl_check VALUES (1, 'written on primary');

-- <standby-host>
SELECT * FROM repl_check;                            -- row 1 is visible
INSERT INTO repl_check VALUES (2, 'x');              -- must fail: read-only transaction
```

## 7. Split-brain drill and recovery with pg_rewind

This creates two primaries on purpose. Use it on a lab setup only.

### 7.1 Preconditions

- Section 6 passes.
- Keep the replication password available for `pg_rewind`.
- The primary's archiving must not write to the shared repo while the drill runs. Disable it with a drill file that sorts after `90-replication.conf` (for example `95-drill.conf` with `archive_command = 'true'`), then remove it when the drill ends.

### 7.2 Generate the split

1. Promote the standby while the primary still runs. On `<standby-host>`:

   ```sql
   SELECT pg_promote(wait => true);
   ```

2. Write different rows on each side:

   ```sql
   -- <primary-host> (still a primary)
   INSERT INTO repl_check VALUES (100, 'split: only on <primary-host>');

   -- <standby-host> (new primary)
   INSERT INTO repl_check VALUES (200, 'split: only on <standby-host>');
   ```

3. Confirm both are primaries on different timelines:

   ```sql
   SELECT pg_is_in_recovery();                        -- f on both
   SELECT timeline_id FROM pg_control_checkpoint();   -- 1 on <primary-host>, 2 on <standby-host>
   ```

### 7.3 Resolve with pg_rewind

Choose `<standby-host>` as the surviving primary. Rows written only on `<primary-host>` are lost when it is rewound. Save them first if you need them:

```sql
-- <primary-host>
COPY (SELECT * FROM repl_check WHERE id = 100) TO '/tmp/split-only.csv' CSV;
```

1. **Stop the old primary cleanly.** On `<primary-host>` (`root`):

   ```bash
   systemctl stop postgresql
   /usr/pgsql-16/bin/pg_controldata <primary-data-dir> | grep 'Database cluster state'   # must say: shut down
   ```

2. **Rewind onto the surviving primary's timeline.** On `<primary-host>` as `postgres`:

   ```bash
   /usr/pgsql-16/bin/pg_rewind \
     --target-pgdata=<primary-data-dir> \
     --source-server="host=<standby-host> port=5432 user=replicator dbname=postgres password=<replicator-password>" \
     --progress
   ```

   Do not use `-R`. The playbook resets `postgresql.auto.conf`, which would remove what `-R` writes. Use the file in section 4 instead.

   `pg_rewind` fetches any WAL it needs through `restore_command` (see 09-pgbackrest.md section 9.9.1).

3. **Make the old primary a standby.** On `<primary-host>` (`root`):

   ```bash
   touch <primary-data-dir>/standby.signal
   chown postgres:postgres <primary-data-dir>/standby.signal
   ```

   Add to `conf.d/90-replication.conf` on `<primary-host>`:

   ```conf
   primary_conninfo = 'host=<standby-host> port=5432 user=replicator application_name=<primary-host>'
   ```

   Then `systemctl start postgresql`.

4. **Remove the drill file** on `<primary-host>` and restart PostgreSQL.

### 7.4 Verify

On `<standby-host>`:

```sql
SELECT application_name, state FROM pg_stat_replication;   -- <primary-host> must appear
```

On `<primary-host>`:

```sql
SELECT pg_is_in_recovery();                              -- t
SELECT id, note FROM repl_check ORDER BY id;             -- id 100 gone; id 200 present
```

Take a new full backup on the new primary, following 09-pgbackrest.md section 9.9.2.

### 7.5 Troubleshooting

- `target server must be shut down cleanly`: run `systemctl stop postgresql` on the old primary, then retry.
- Missing WAL during rewind: check `restore_command` and the repo mount. See 09-pgbackrest.md sections 9.5 and 9.13.

## 8. Routine checks

On `<primary-host>`:

```sql
SELECT application_name, state, replay_lag FROM pg_stat_replication;
```

On `<standby-host>`:

```sql
SELECT pg_is_in_recovery(), pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn();
```

For backup checks, see 09-pgbackrest.md section 9.9.4.
