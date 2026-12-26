# Streaming Replication: primary → standby (manual)

This is a manual procedure. It does **not** change the Ansible playbooks.

All pgBackRest steps (repo mount, repo path, stanza, config file, archive and restore commands, standby restore) are in [setup-configuration/config-steps/09-pgbackrest.md](../setup-configuration/config-steps/09-pgbackrest.md). This file refers to those sections and does not repeat them.

## Placeholders

| Placeholder             | Meaning                                                                    | Example                          |
| ----------------------- | -------------------------------------------------------------------------- | -------------------------------- |
| `<primary-host>`        | Host name of the primary container. It is also the pgBackRest stanza name. | `centos-pg1`                     |
| `<standby-host>`        | Host name of the standby container                                         | `centos-pg2`                     |
| `<replicator-password>` | Password of the replication role                                           | (choose one, keep it out of git) |
| `<standby-ip-range>`    | Subnet the standby connects from                                           | `172.18.0.0/16` (lab-network)    |
| `<primary-data-dir>`    | Data directory on both nodes                                               | `/var/lib/pgsql/16/data`         |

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

`pg_rewind` (section 7) reads files on the source server through file functions. `replicator` needs execute rights on them. Without these grants, `pg_rewind` fails with `permission denied for function pg_read_binary_file`:

```sql
GRANT EXECUTE ON FUNCTION pg_read_binary_file(text), pg_read_binary_file(text,boolean), pg_read_binary_file(text,bigint,bigint), pg_read_binary_file(text,bigint,bigint,boolean), pg_stat_file(text,boolean), pg_ls_dir(text,boolean,boolean) TO replicator;
```

Pass all four `pg_read_binary_file` overloads: `pg_rewind` reads data files with the four-argument form, so granting only the one-argument form still fails with the same error. Granting the `pg_read_server_files` role is not enough on its own here: in this cluster its ACLs on these functions are empty (`proacl` shows only `postgres=X`). Check with:

```sql
SELECT has_function_privilege('replicator','pg_read_binary_file(text)','EXECUTE');   -- t
```

Grants replicate to the standby, so one grant on the primary covers both nodes.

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

Check the control file on both nodes. Run as `postgres` (or as `root` with `su -s /bin/sh postgres -c`):

```bash
/usr/pgsql-16/bin/pg_controldata -D <primary-data-dir> | grep -E 'Database cluster state|TimeLineID|Latest checkpoint location|Database system identifier'
```

- `<primary-host>`: `Database cluster state: in production`, timeline `1`.
- `<standby-host>`: `Database cluster state: in archive recovery`, timeline as received by the standby.
- Both nodes must show the same `Database system identifier`. A different value means they are not the same cluster.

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

This drill makes the primary go down, promotes the standby, and then lets the old primary start again and accept writes. The result is two primaries. Use it on a lab setup only.

Scenario:

1. `<primary-host>` crashes.
2. `<standby-host>` is promoted and accepts writes.
3. `<primary-host>` starts again without `standby.signal`, so it comes up as a primary and also accepts writes.
4. Resolve it with `pg_rewind`: the old primary becomes a standby of the new primary.

### 7.1 Preconditions

- Section 6 passes, and `pg_stat_replication` on `<primary-host>` shows `<standby-host>` streaming.
- `<primary-host>` has no `standby.signal` (it is the primary). Check: `ls <primary-data-dir>/standby.signal` must fail.
- Keep the replication password available for `pg_rewind`.
- `replicator` has EXECUTE on the file functions (section 2). Check on the current primary: `SELECT has_function_privilege('replicator','pg_read_binary_file(text)','EXECUTE');` returns `t`.
- A dry run passes before the real rewind: `pg_rewind ... --dry-run --progress` ends with `pg_rewind: Done!`.
- The old primary must not archive WAL into the shared repo while the drill runs, because its timeline would then mix with the new primary's. Create the drill file **before** the crash, on `<primary-host>` (`root`):

  ```bash
  echo "archive_command = 'true'" > <primary-data-dir>/conf.d/95-drill.conf
  chown postgres:postgres <primary-data-dir>/conf.d/95-drill.conf
  su -s /bin/sh postgres -c "psql -tAc 'SELECT pg_reload_conf()'"
  ```

  `95-drill.conf` sorts after `90-replication.conf`, so its `archive_command` wins. Remove it in section 7.6.

### 7.2 Baseline

On `<primary-host>`:

```sql
SELECT pg_is_in_recovery();                        -- f
SELECT timeline_id FROM pg_control_checkpoint();   -- 1
```

On `<standby-host>`:

```sql
SELECT pg_is_in_recovery();                        -- t
```

Write one row on the primary, so you can see it later:

```sql
-- <primary-host>
INSERT INTO repl_check VALUES (1, 'baseline before drill');
```

### 7.3 The primary goes down

Simulate a crash, not a clean stop. On `<primary-host>` (`root`):

```bash
systemctl kill -s SIGKILL postgresql
systemctl stop postgresql                            # cancels the automatic restart, see note below
systemctl is-active postgresql                       # inactive (or failed)
ps -ef | grep '[p]ostgres:'                          # no output
/usr/pgsql-16/bin/pg_controldata -D <primary-data-dir> | grep 'Database cluster state'   # in production (crash left it unclean)
```

Note: the playbook's unit has `Restart=on-failure` and `RestartSec=10`. A SIGKILL counts as a failure, so systemd starts PostgreSQL again after 10 seconds. `systemctl disable` does not prevent this, because it only affects start at boot. `systemctl stop` run right after the kill cancels the pending restart. Run `systemctl stop` within 10 seconds of the kill. Check that the drill target is `<primary-host>` before you kill anything.

On `<standby-host>`, the WAL receiver now reports no connection. Confirm:

```sql
SELECT status FROM pg_stat_wal_receiver;             -- no row, or a non-streaming status
```

### 7.4 Promote the standby

On `<standby-host>`:

```sql
SELECT pg_promote(wait => true);
SELECT pg_is_in_recovery();                          -- f
SELECT timeline_id FROM pg_control_checkpoint();     -- 2 after the promotion checkpoint
INSERT INTO repl_check VALUES (200, 'split: written on promoted <standby-host>');
```

### 7.5 The old primary comes back and accepts writes

Start the old primary. It has no `standby.signal`, so it opens as a primary on timeline 1. On `<primary-host>` (`root`):

```bash
systemctl start postgresql
```

As `postgres`, check that it accepts writes:

```sql
-- <primary-host>
SELECT pg_is_in_recovery();                          -- f  (it thinks it is the primary)
INSERT INTO repl_check VALUES (100, 'split: written on old <primary-host>');
SELECT id, note FROM repl_check ORDER BY id;         -- rows 1, 100 here; 1, 200 on <standby-host>
```

Now both nodes are primaries:

```sql
-- <primary-host>
SELECT timeline_id FROM pg_control_checkpoint();     -- 1

-- <standby-host>
SELECT timeline_id FROM pg_control_checkpoint();     -- 2
```

Both accept writes. Their rows differ. This is the split brain.

### 7.6 Resolve with pg_rewind

Choose `<standby-host>` as the surviving primary, because it has the newer timeline. Rows written only on `<primary-host>` (id 100) will be lost when it is rewound. Save them first:

```sql
-- <primary-host>
COPY (SELECT * FROM repl_check WHERE id = 100) TO '/tmp/split-only.csv' CSV;
```

1. **Stop the old primary cleanly.** `pg_rewind` needs the target to be shut down cleanly. On `<primary-host>` (`root`):

   ```bash
   systemctl stop postgresql
   /usr/pgsql-16/bin/pg_controldata -D <primary-data-dir> | grep 'Database cluster state'   # must say: shut down
   ```

   If it says `in production` or `in crash recovery`, start PostgreSQL once and stop it again with `systemctl stop postgresql`, then check again.

2. **Rewind onto the surviving primary's timeline.** On `<primary-host>` as `postgres`:

   ```bash
   /usr/pgsql-16/bin/pg_rewind \
     --target-pgdata=<primary-data-dir> \
     --source-server="host=<standby-host> port=5432 user=replicator dbname=postgres password=<replicator-password>" \
     --progress
   ```

   Do not use `-R`. The playbook resets `postgresql.auto.conf`, which would remove what `-R` writes. Use `conf.d/90-replication.conf` (section 4) instead.

   `pg_rewind` fetches any WAL it needs through `restore_command` in `90-replication.conf`.

3. **Make the old primary a standby.** On `<primary-host>` (`root`):

   ```bash
   touch <primary-data-dir>/standby.signal
   chown postgres:postgres <primary-data-dir>/standby.signal
   ```

   Add to `conf.d/90-replication.conf` on `<primary-host>`:

   ```conf
   primary_conninfo = 'host=<standby-host> port=5432 user=replicator application_name=<primary-host>'
   ```

4. **Remove the drill file** and start PostgreSQL:

   ```bash
   rm <primary-data-dir>/conf.d/95-drill.conf
   systemctl start postgresql
   ```

### 7.7 Verify

On `<standby-host>` (new primary):

```sql
SELECT application_name, state FROM pg_stat_replication;   -- <primary-host> must appear, state streaming
```

Control file on both nodes. Run as `postgres`:

```bash
# <standby-host> (new primary): timeline 2, state in production
/usr/pgsql-16/bin/pg_controldata -D <primary-data-dir> | grep -E 'Database cluster state|Latest checkpoint.s TimeLineID'

# <primary-host> (now a standby): state in archive recovery, timeline 2 after the rewind
/usr/pgsql-16/bin/pg_controldata -D <primary-data-dir> | grep -E 'Database cluster state|Latest checkpoint.s TimeLineID|Database system identifier'
```

Both nodes must show the same `Database system identifier`. The `Latest checkpoint's TimeLineID` on `<primary-host>` must be `2` after the rewind and the restart.

On `<primary-host>` (now a standby):

```sql
SELECT pg_is_in_recovery();                                -- t
SELECT status, received_tli FROM pg_stat_wal_receiver;     -- streaming, received_tli 2
SELECT id, note FROM repl_check ORDER BY id;               -- id 100 gone; id 200 present
```

Take a new full backup on the new primary, following 09-pgbackrest.md section 9.9.2. Archiving now runs only on `<standby-host>`.

### 7.8 Troubleshooting

- `target server must be shut down cleanly`: stop PostgreSQL on the old primary, then retry. After a crash, start and stop it once before `pg_rewind`.
- `could not find previous WAL` or missing WAL during rewind: check `restore_command` in `90-replication.conf` and the repo mount (09-pgbackrest.md sections 9.5 and 9.13).
- The old primary never reaches `streaming`: the `replicator` line in `.pgpass` (section 5, step 4) and `pg_hba.conf` (section 3) must still be in place.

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
