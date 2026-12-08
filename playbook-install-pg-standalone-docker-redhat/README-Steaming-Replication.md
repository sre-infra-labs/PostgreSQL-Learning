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

## 0. Pre-flight checklist

Do not start section 2 until each of these passes:

- [ ] Share and credentials (method 2): 09-pgbackrest.md section 9.5.5 passes on both `centos-pg1` and `centos-pg2`, including `WRITE-OK`.
- [ ] Or SFTP (method 6): 09-pgbackrest.md section 9.6b.6 passes on both nodes, including `SHELL-REFUSED`.
- [ ] Server side: "Verify the Samba setup" or "Verify the SFTP server" in `Linux-Learning/Fresh-Linux-OS-Setup/Sofwares-n-Config.md` passes on `ryzen9`.
- [ ] `pgbackrest --stanza=<primary-host> check` passes on the primary.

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

   Template (run on `<standby-host>`, as `postgres`; the command itself is in 09-pgbackrest.md section 9.10.1):

   ```bash
   pgbackrest --stanza=<primary-host> --type=standby restore
   ```

   Replace `<primary-host>` with the primary's host name (for example `centos-pg1`). Use the same stanza name the primary uses, not `<standby-host>`.
3. Set the connection to the primary in `conf.d/90-replication.conf` on `<standby-host>`:

   ```conf
   primary_conninfo = 'host=<primary-host> port=5432 user=replicator application_name=<standby-host>'
   ```

4. Add a `replicator` line to `~/.pgpass` for the `postgres` OS user on `<standby-host>`. Append it; do not replace the file, which may hold other lines:

   ```bash
   echo "<primary-host>:5432:*:replicator:<replicator-password>" >> /var/lib/pgsql/.pgpass
   chown postgres:postgres /var/lib/pgsql/.pgpass
   chmod 0600 /var/lib/pgsql/.pgpass
   ```

   The file must have a line whose user field is `replicator`. A line for `postgres` does not help, because `primary_conninfo` connects as `replicator`. Check the fields without printing the password:

   ```bash
   awk -F: '{print "host=" $1 " port=" $2 " db=" $3 " user=" $4}' /var/lib/pgsql/.pgpass
   ```

   The output must include `user=replicator`.

   Test the login. It must print `1` with no password prompt:

   ```bash
   su -s /bin/sh postgres -c "psql -h <primary-host> -U replicator -d postgres -tAc 'SELECT 1'"
   ```

   If it asks for a password or fails with `password authentication failed`, the password in `.pgpass` does not match the role on `<primary-host>`. Reset it there with `ALTER ROLE replicator PASSWORD '<replicator-password>';`.

5. Start PostgreSQL on `<standby-host>`. If it was already running, restart it, because `primary_conninfo` is read at start.

   ```bash
   systemctl restart postgresql
   ```

6. Confirm streaming. The WAL receiver must have one row with status `streaming`:

   ```sql
   -- <standby-host>
   SELECT status, sender_host FROM pg_stat_wal_receiver;
   ```

   If there is no row, read the last lines of the newest file in `/var/log/postgresql/` on `<standby-host>` (`tail -n 50`). `no password supplied` means `.pgpass` has no `replicator` line. `password authentication failed` means the password is wrong.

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
