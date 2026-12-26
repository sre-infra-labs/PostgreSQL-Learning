# Docker-Based PostgreSQL Standalone — CentOS Stream 9 (RHEL family)

A simplified Ansible playbook for installing a **standalone PostgreSQL** database in a
**CentOS Stream 9** Docker container with pgBackRest.

This is the RHEL-family variant of `playbook-install-pg-standalone-docker` (Ubuntu 24.04).
The workflow, variables and role structure are the same; the OS-specific pieces were
rewritten for `dnf`, the PGDG yum repository, and the RPM file layout.

## Quick Overview

This playbook:
- **Creates a Docker container** named `docpg-standalone` on a custom `lab-network`
- **Builds a CentOS Stream 9 image** (`quay.io/centos/centos:stream9`) with systemd and sshd
- **Installs PostgreSQL** (PGDG RPMs) with pgBackRest, plus pg_cron and other optional extensions
- **Configures pgBackRest** for backups and WAL archiving
- **Creates application users** (dba_rw, dba_ro) and a database named `dba`

## Structure

- **hosts.yml** — Inventory with a single `standalone` group containing one PostgreSQL node
- **site.yml** — Master playbook: Phase 1 (Docker) then Phase 2 (PostgreSQL)
- **playbook-setup-docker.yml** — Phase 1: network check, image build, container creation
- **playbook-install-pg-standalone.yml** — Phase 2: install and configure PostgreSQL
- **playbook-cleanup.yml** — Tear down the container and network
- **Dockerfile** — CentOS Stream 9 base, systemd as PID 1, sshd, `ansible` user
- **roles/docker_infrastructure** — Docker network, image and container setup
- **roles/pg_standalone** — PostgreSQL installation and configuration

## What Changed from the Ubuntu Version

| Area            | Ubuntu (`playbook-install-pg-standalone-docker`)                    | CentOS Stream 9 (this playbook)                                                       |
| --------------- | ------------------------------------------------------------------- | ------------------------------------------------------------------------------------- |
| Base image      | `ubuntu:24.04`                                                      | `quay.io/centos/centos:stream9`                                                       |
| Package manager | `apt`                                                               | `dnf` (`ansible.builtin.dnf`)                                                         |
| PGDG source     | `apt.postgresql.org` apt repo + GPG key                             | `pgdg-redhat-repo-latest.noarch.rpm`; built-in `postgresql` AppStream module disabled |
| Package names   | `postgresql-18`, `postgresql-server-dev-18`, `postgresql-18-cron` … | `postgresql16-server`, `postgresql16`, `pg_cron_16` …                                 |
| Binaries        | `/usr/lib/postgresql/<ver>/bin`                                     | `/usr/pgsql-<ver>/bin`                                                                |
| Data directory  | `/var/lib/postgresql/<ver>/main`                                    | `/var/lib/pgsql/<ver>/data`                                                           |
| postgres home   | `/var/lib/postgresql`                                               | `/var/lib/pgsql`                                                                      |
| Locale          | `locale-gen` / `update-locale`                                      | `glibc-langpack-en` (C.UTF-8 is built in)                                             |
| Default cluster | `pg_dropcluster` of the packaged `main` cluster                     | Not applicable (RPMs do not create a cluster)                                         |
| Socket dir      | Created by package                                                  | Created + recreated at boot via `tmpfiles.d`                                          |
| SSH service     | `ssh`                                                               | `sshd`                                                                                |
| Image name      | `pg-standalone-node:latest`                                         | `pg-standalone-node-centos:latest`                                                    |
| Volume prefixes | `pg-standalone-*`                                                   | `pg-standalone-rhel-*` (so the two never share data)                                  |

Packages dropped from the Ubuntu list because they have no default CentOS Stream 9
package: `lsb-release`, `tldr` (EPEL), `pg-permissions` (PGDG name not verified).
`inetutils-ping` became `iputils`; `vim` became `vim-enhanced`. `curl` is not
installed separately because the CentOS Stream image ships `curl-minimal`, which
provides the same `/usr/bin/curl` and conflicts with the full `curl` package.

`postgresql16-devel` (PGXS headers for building extensions) and `libpq-devel` are not installed:
the PGDG `-devel` package requires `perl(IPC::Run)`, which comes from the CRB repo, and it is pulled
in by the PGDG `libpq-devel` candidate. `python3-psycopg2` provides the driver used by the
`community.postgresql` modules. To build extensions later, enable CRB and install the package
manually (`dnf config-manager --set-enabled crb && dnf install postgresql16-devel`).

Other RHEL-specific fixes in this playbook:
- PGDG repo URLs use `$releasever_major.$releasever_minor`, which CentOS Stream breaks (`releasever`
  is `9-stream`). The repository task rewrites them to the major-only path.
- The PGDG signing key is imported with `rpm_key` before the repo RPM is installed, because
  the Ansible `dnf` module does not auto-import keys.

## Configuration

### 1. Customize hosts.yml

```yaml
all:
  children:
    standalone:
      hosts:
        docpg-standalone:
          ip: "172.19.0.11"   # Adjust as needed

  vars:
    docker_network: lab-network
    docker_network_subnet: "172.19.0.0/16"
```

The IP must fall inside `docker_network_subnet`, and that network must already exist (Phase 1 does not create it).

### 2. Customize vars/dba_vars.yml

```yaml
postgresql_version: "16"
postgresql_port: "5432"
db_name: "dba"
db_user_rw: dba_rw
db_user_ro: dba_ro
```

`postgresql_version` must be a major version available in the PGDG RHEL repository.

### 3. Setup Secrets (sensitive-values)

```bash
cd playbook-install-pg-standalone-docker-redhat/

# Start from the sample
cp sensitive-values-sample sensitive-values

# Edit with your actual passwords
vi sensitive-values

# Encrypt with Ansible Vault
ansible-vault encrypt sensitive-values --vault-password-file=vault-pass
```

The `vault-pass` file contains the vault password. Change it for production.

## Setup Instructions

### Phase 1: Create Docker Network

```bash
cd playbook-install-pg-standalone-docker-redhat/

# Create the Docker network (one-time setup)
docker network create --driver bridge --subnet=172.19.0.0/16 lab-network
```

### Phase 2: Run Full Installation

```bash
# Run both phases (Docker setup + PostgreSQL install)
ansible-playbook site.yml --vault-password-file=vault-pass

# Or run phases individually:

# Phase 1 only: Setup Docker infrastructure
ansible-playbook playbook-setup-docker.yml

# Phase 2 only: Install PostgreSQL
ansible-playbook -i hosts.yml playbook-install-pg-standalone.yml --vault-password-file=vault-pass
```

### Reinitialize (Fresh Install)

```bash
# Full cleanup (containers)
ansible-playbook playbook-cleanup.yml

# Then re-run Phase 1 + Phase 2
ansible-playbook site.yml --vault-password-file=vault-pass
```

Note: the cleanup playbook removes the container and network. Named volumes
(`pg-standalone-rhel-*`) are kept. Data lives on these volumes, and the playbook
refuses to run if `/var/lib/pgsql`, `/var/log`, or `/var/lib/pgbackrest` are not
mounted volumes. An existing data directory is kept on re-runs. Only
`reinit_cluster: true` (in `vars/dba_vars.yml`) or `-e reinit_cluster=true` wipes it, and
`cleanup_pgbackrest_backups` (same two places) also expires pgBackRest backups.

## Services Inside Container

Access services via `docker exec <container_name>`:

| Service    | Port | Notes         |
| ---------- | ---- | ------------- |
| PostgreSQL | 5432 | Main database |

## Connect from Mac Host

```bash
# List running containers
docker ps --filter name=docpg-standalone

# Connect via docker exec
docker exec -u postgres docpg-standalone psql -c "SELECT version();"

# Or use the .pgpass file for passwordless access
docker exec docpg-standalone psql -h 127.0.0.1 -U dba_rw dba
```

## Configurable Parameters

### Container & Network
- `docker_network` — Docker network name (default: lab-network)
- `docker_network_subnet` — Network CIDR (default: 172.19.0.0/16)
- Container IP — Set via `hosts.yml`
- `pg_node_image` — Image tag (default: pg-standalone-node-centos:latest)

### PostgreSQL
- `postgresql_version` — PG major version from PGDG (default: 16)
- `postgresql_port` — PG listen port (default: 5432)
- `postgresql_locale` — Locale for initdb (default: C.UTF-8)
- `postgresql_data_checksums` — Enable checksums (default: true)

### Application
- `db_name` — Main application database (default: dba)
- `db_user_rw` — Read-write user (default: dba_rw)
- `db_user_ro` — Read-only user (default: dba_ro)

### pgBackRest

pgBackRest setup, repository methods, stanza naming, retention, and the manual checks are documented in [09-pgbackrest.md](../setup-configuration/config-steps/09-pgbackrest.md). Use method 1, 2, 4, or 5 for this container, since method 3 (SSH) needs bidirectional SSH for the `postgres` user.

The stanza is the container's host name (`pgbackrest_stanza_name: "{{ inventory_hostname }}"`), so each container has its own folder in the shared backup volume. Retention (`pgbackrest_repo1_retention_full`) still uses an older default of 7 and does not match the standard in `09-pgbackrest.md` (2 full, 7 diff).

PostgreSQL settings are split this way:
- `postgresql.conf` keeps `listen_addresses` and `include_dir = 'conf.d'`.
- `conf.d/dba.conf` holds all other settings, generated from `templates/dba.conf.j2`.
- `postgresql.auto.conf` is reset to a header-only file, so `ALTER SYSTEM` values cannot override `conf.d`.

## Cleanup

```bash
# Remove the container (keeps network, image and volumes)
ansible-playbook playbook-cleanup.yml

# Manually clean up Docker network (if not shared with other containers)
docker network rm lab-network
```

## Tips

1. **Reuse the lab-network** — `playbook-setup-docker.yml` requires the network to exist first.
   Use the same network for all lab containers.

2. **Check container logs** — Review setup progress:
   ```bash
   docker exec docpg-standalone journalctl -u postgresql -f
   docker exec docpg-standalone tail -f /var/log/postgresql/postgresql-*.log
   ```

3. **Reinitialize after failures** — Use `-e reinit_cluster=true` (or set `reinit_cluster: true` in `vars/dba_vars.yml`; `-e` overrides the file). Keep the file value `false` so a normal run never wipes data:
   ```bash
   ansible-playbook -i hosts.yml playbook-install-pg-standalone.yml \
     --vault-password-file=vault-pass -e reinit_cluster=true
   ```

4. **Run specific tasks** — Use Ansible tags:
   ```bash
   # PostgreSQL setup only
   ansible-playbook -i hosts.yml playbook-install-pg-standalone.yml \
     --vault-password-file=vault-pass --tags postgresql

   # PostgreSQL and pgBackRest configuration only
   ansible-playbook -i hosts.yml playbook-install-pg-standalone.yml \
     --vault-password-file=vault-pass --tags postgresql,pgbackrest
   ```

## Troubleshooting

### Container won't start
```bash
docker logs docpg-standalone
docker inspect docpg-standalone
```

### PostgreSQL fails to initialize
```bash
docker exec docpg-standalone journalctl -u postgresql -n 100
docker exec docpg-standalone ls -la /var/lib/pgsql/16/data/
```

### Package not found (PGDG)
```bash
# Confirm the repo is enabled and what PostgreSQL packages it offers
docker exec docpg-standalone dnf repolist | grep -i pgdg
docker exec docpg-standalone dnf list --available 'postgresql16*'
```

### Connectivity issues
```bash
# Test network access inside container
docker exec docpg-standalone ping 172.19.0.1
```
