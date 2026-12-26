## 9. Backups with pgBackRest

This is the single reference for pgBackRest setup in this repo. Other files that used to hold pgBackRest details now point here.

### 9.0 Standards used everywhere

| Item | Standard |
| ---- | -------- |
| Config file | `/etc/pgbackrest/pgbackrest.conf`, owner `postgres`. Mode `0644` for methods 1, 2, 3, and 5 (no secrets, same as the working `sqlred` setup). Mode `0600` for method 4, which holds the access key secret. |
| Stanza name | The **hostname of the PostgreSQL host** (for example `sqlred`). Use the same name in `archive_command`, `restore_command`, and every pgbackrest command. |
| Log directory | `/var/log/pgbackrest` (owner `postgres`, mode `0750`) |
| Spool directory | `/var/spool/pgbackrest` (owner `postgres`, mode `0750`), used with `archive-async=y` |
| Full retention | `repo1-retention-full=2` |
| Differential retention | `repo1-retention-diff=7` |
| Backup schedule | Sunday full, Monday–Saturday differential, daily `check` (section 9.9) |

pgBackRest creates `backup/<stanza>` and `archive/<stanza>` folders under `repo1-path`. Because the stanza is the host name, each host's backups land in a folder named after that host. Do not use `default` or `main` as a stanza name.

### Where to run each command

Each code block starts with a **Run on** line. Use these host names:

- **PostgreSQL host** (the VM or server running PostgreSQL; for a container, open a shell in it first: `docker exec -it <container> bash`, or `podman exec -it <container> bash`)
- **ryzen9** (KVM host and repo host, Ubuntu)
- **Admin workstation** (the machine where you create the CA and certificates; never copy `ca.key` to a database host)
- **AWS console** (IAM or S3 web UI). Do not run this in a shell; paste the JSON into the console.
- **Patroni config** (set in `patroni.yml` on the cluster; Patroni applies it through the DCS)

Method 2 (SMB) uses the `ryzen9` share that already exists. Method 5 uses the admin workstation only to create the certificates.

Replace the placeholders:

- `<hostname>`: the PostgreSQL host name, which is also the stanza name.
- `<ver>` and `<cluster>`: the major version and cluster name. Ubuntu/Debian data directory: `/var/lib/postgresql/<ver>/<cluster>`. RHEL data directory: `/var/lib/pgsql/<ver>/data`.

### 9.1 Choose a repository method

| # | Method | Repo location | Works in Docker containers? |
| - | ------ | ------------- | --------------------------- |
| 1 | Local directory on the same PostgreSQL host | `/var/lib/pgbackrest` | Yes, if the path is a volume |
| 2 | SMB share on the KVM host `ryzen9`, authenticated with a credentials file, mounted on the PostgreSQL host | `/mnt/pgbackrest-repo/pgbackrest_backups` (on `ryzen9`: `/stale-storage/share-stalestorage/pgbackrest_backups`) | Yes, with a CIFS mount inside the container |
| 3 | SSH to the KVM host `ryzen9` (pgbackrest runs on both ends) | `/stale-storage/share-stalestorage/pgbackrest_backups` on `ryzen9` | **No.** It needs passwordless SSH in both directions for the `postgres` user, so use methods 2, 4, or 5 in containers. |
| 6 | SFTP to the KVM host `ryzen9` (OpenSSH SFTP subsystem only; pgbackrest runs on the PostgreSQL host only) | `/stale-storage/ftp-stalestorage/pgbackrest` on `ryzen9` | Yes, with the key and `known_hosts` files in the container. No CIFS mount needed. |
| 4 | Amazon S3 with an access key and secret key | `s3://<bucket>/pgbackrest` | Yes |
| 5 | Amazon S3 with IAM Roles Anywhere (no stored keys) | `s3://<bucket>/pgbackrest` | Yes, if the certificate files are mounted |

Only one method is active per stanza. For a second copy, add `repo2-*` options (see section 9.10).

### 9.2 Install

> **Run on:** PostgreSQL host

```bash
sudo apt update && sudo apt install -y pgbackrest      # Ubuntu/Debian
sudo dnf install -y pgbackrest                         # RHEL/Fedora
sudo dnf install -y pgdg-libssh2                       # RHEL/CentOS 9 with PGDG: libssh2 is not in the base repos; pgbackrest pulls it in automatically
pgbackrest version
```

For method 3 the pgbackrest version must be **identical** on the PostgreSQL host and on `ryzen9`, including the patch level. A mismatch makes the remote process fail when the connection opens.

Create the shared directories and the config file (every method):

> **Run on:** PostgreSQL host

```bash
sudo install -d -o postgres -g postgres -m 0750 /var/log/pgbackrest
sudo install -d -o postgres -g postgres -m 0750 /var/spool/pgbackrest
sudo install -d -m 0755 /etc/pgbackrest
sudo touch /etc/pgbackrest/pgbackrest.conf
sudo chown postgres:postgres /etc/pgbackrest/pgbackrest.conf
sudo chmod 0644 /etc/pgbackrest/pgbackrest.conf    # 0600 for method 4 (secret key in file)
```

### 9.3 Common `[global]` block

Every method starts from this block. Add the method-specific repo lines from sections 9.4 to 9.8.

> **Run on:** PostgreSQL host

```ini
[global]
start-fast=y
archive-async=y
spool-path=/var/spool/pgbackrest
process-max=2
compress-type=zst
log-path=/var/log/pgbackrest
log-level-console=info
log-level-file=detail
repo1-retention-full=2
repo1-retention-diff=7

[<hostname>]
pg1-path=/var/lib/postgresql/<ver>/<cluster>
pg1-port=5432
pg1-user=postgres
```

On RHEL, set `pg1-path=/var/lib/pgsql/<ver>/data`.

### 9.4 Method 1: Local repository on the same host

> **Run on:** PostgreSQL host

```ini
[global]
repo1-path=/var/lib/pgbackrest
```

Create the directory:

> **Run on:** PostgreSQL host

```bash
sudo install -d -o postgres -g postgres -m 0750 /var/lib/pgbackrest
```

### 9.5 Method 2: SMB share from `ryzen9` (no SSH, credentials file)

`ryzen9` exports `/stale-storage/share-stalestorage` as the Samba share `share-stalestorage`. Access is authenticated: only members of the `sambashare` group can connect, and only that group can write. Guest access is not used. The share setup is in `Linux-Learning/Fresh-Linux-OS-Setup/Sofwares-n-Config.md`, section "Shared Folders (samba) when using Ubuntu-Mate-Desktop".

The repo is the `pgbackrest_backups` folder inside the share. The PostgreSQL host mounts the share with a service user, `pgbackrest`, which is a member of `sambashare`.

#### 9.5.1 Service user on ryzen9

> **Run on:** ryzen9 (once; needs sudo)

Create the `pgbackrest` Samba user and the group-writable repo folder. The repo folder must be group `sambashare`, mode `2775`, with an access ACL giving `sambashare` `rwx`, not only a default ACL. The steps are in [Linux-Learning/Fresh-Linux-OS-Setup/Sofwares-n-Config.md](../../../Linux-Learning/Fresh-Linux-OS-Setup/Sofwares-n-Config.md), section "Shared Folders (samba) when using Ubuntu-Mate-Desktop", under "Service account for backup clients". Use the Samba password from there in step 9.5.2.

#### 9.5.2 Credentials file on the PostgreSQL host

> **Run on:** PostgreSQL host (container shell as `root` in a container)

```bash
sudo install -m 600 /dev/null /etc/pgbackrest-smb.cred
sudo tee /etc/pgbackrest-smb.cred > /dev/null <<'EOF'
username=pgbackrest
password=<SMB_PASSWORD>
domain=WORKGROUP
EOF
sudo chmod 600 /etc/pgbackrest-smb.cred
```

Replace `<SMB_PASSWORD>` with the Samba password from step 9.5.1. The file must stay mode `0600`, owned by `root`.

#### 9.5.3 Mount the share

> **Run on:** PostgreSQL host

```bash
sudo dnf install -y cifs-utils          # Ubuntu/Debian: sudo apt install -y cifs-utils
sudo mkdir -p /mnt/pgbackrest-repo
sudo mount -t cifs //ryzen9/share-stalestorage /mnt/pgbackrest-repo \
  -o credentials=/etc/pgbackrest-smb.cred,uid=postgres,gid=postgres,dir_mode=0750,file_mode=0640,nobrl,mfsymlinks,vers=3.1.1
sudo -u postgres sh -c 'echo x > /mnt/pgbackrest-repo/pgbackrest_backups/_wtest && rm /mnt/pgbackrest-repo/pgbackrest_backups/_wtest && echo WRITE-OK'
```

`mfsymlinks` is required: pgbackrest creates a `latest` symlink after each backup, and CIFS needs this option to emulate symlinks. The test writes into the repo folder, because that is the folder pgBackRest uses.

Make the mount permanent. Add this line to `/etc/fstab`:

> **Run on:** PostgreSQL host

```text
//ryzen9/share-stalestorage  /mnt/pgbackrest-repo  cifs  credentials=/etc/pgbackrest-smb.cred,uid=postgres,gid=postgres,dir_mode=0750,file_mode=0640,nobrl,mfsymlinks,vers=3.1.1,_netdev,x-systemd.automount  0  0
```

Then run `sudo systemctl daemon-reload && sudo mount -a`.

Repo lines for `/etc/pgbackrest/pgbackrest.conf`:

> **Run on:** PostgreSQL host

```ini
[global]
repo1-path=/mnt/pgbackrest-repo/pgbackrest_backups
```

#### 9.5.4 Troubleshooting

- `mount error(13): Permission denied` or `NT_STATUS_LOGON_FAILURE`: the Samba password in `/etc/pgbackrest-smb.cred` is wrong, or the user is not in `sambashare`.
- `Permission denied` on writes: check the folder on `ryzen9` (`ls -ld` should show group `sambashare` and mode `drwxrwsr-x`) and that `pgbackrest` is in the group.
- Containers: the mount and `/etc/fstab` entry live in the container's writable layer. Repeat 9.5.2 and 9.5.3 after a container recreate.

#### 9.5.5 Verification (method 2)

Run on `ryzen9` first. The repo folder must show `sambashare` with write permission for the group:

```bash
stat -c '%a %U:%G %n' /stale-storage/share-stalestorage/pgbackrest_backups   # 2775 <uid> sambashare
getfacl -p /stale-storage/share-stalestorage/pgbackrest_backups | grep -E '^group:sambashare|^group::'   # group:sambashare rwx, group:: r-x or rwx
smbclient //127.0.0.1/share-stalestorage -U pgbackrest -c 'put /etc/hostname pgbackrest_backups/_wtest_ryzen; del pgbackrest_backups/_wtest_ryzen' >/dev/null 2>&1 && echo SMB-WRITE-OK   # SMB-WRITE-OK
```

Then run the rest on the PostgreSQL host. Each line has the expected result in its comment:

```bash
findmnt -t cifs /mnt/pgbackrest-repo                                     # target /mnt/pgbackrest-repo, source //ryzen9/share-stalestorage
grep -E 'pgbackrest-repo.*cifs' /proc/mounts | grep -o 'mfsymlinks'      # mfsymlinks
stat -c '%a %U:%G %n' /etc/pgbackrest-smb.cred                           # 600 root:root
sudo -u postgres sh -c 'echo x > /mnt/pgbackrest-repo/pgbackrest_backups/_wtest && rm /mnt/pgbackrest-repo/pgbackrest_backups/_wtest && echo WRITE-OK'   # WRITE-OK
smbclient -L //ryzen9 -U pgbackrest -c 'ls' >/dev/null 2>&1 && echo SMB-LOGIN-OK   # SMB-LOGIN-OK (asks for the Samba password; fails if the file is wrong)
```

After the stanza exists (section 9.9.2), check the repo itself:

```bash
sudo -u postgres pgbackrest --stanza=<hostname> check                   # exit 0, "check command end: completed successfully"
sudo -u postgres pgbackrest --stanza=<hostname> info                    # lists the stanza and its backups
```

The server side of this method is checked in `Linux-Learning/Fresh-Linux-OS-Setup/Sofwares-n-Config.md` ("Verify the Samba setup").

### 9.6 Method 3: SSH to `ryzen9` (pgbackrest on both hosts)

pgBackRest runs on both hosts and talks over its own SSH channel. The `postgres` user on the PostgreSQL host and the `postgres` user on `ryzen9` must trust each other's keys in **both directions**. There is no mount point in this method.

Requirements:

- The same pgbackrest version on both hosts, including the patch level (for example `2.58.0`). A mismatch makes the remote process fail when the connection opens. Check with `pgbackrest version` on each host.
- `libssh2` on the PostgreSQL host. On RHEL/CentOS 9 with PGDG, the package is `pgdg-libssh2` (`sudo dnf install -y pgdg-libssh2`); it is installed automatically with pgbackrest from PGDG. Check with `ldd $(command -v pgbackrest) | grep ssh`, which must show `libssh2.so.1`.
- Name resolution for `ryzen9` on the PostgreSQL host: `echo "192.168.100.1 ryzen9" | sudo tee -a /etc/hosts`.
- The SSH key exchange below.

#### 9.6.1 PostgreSQL host config

> **Run on:** PostgreSQL host

```ini
[global]
repo1-host=ryzen9
repo1-host-user=postgres
repo1-path=/stale-storage/share-stalestorage/pgbackrest_backups
repo1-retention-full=2
repo1-retention-diff=7
log-path=/var/log/pgbackrest
log-level-console=info
log-level-file=detail
```

Use the common `[global]` block from section 9.3 for `spool-path` and the other shared settings. Do not set `pg1-host` on the `ryzen9` side.

#### 9.6.2 SSH key exchange (both directions)

On the PostgreSQL host, as `postgres`:

> **Run on:** PostgreSQL host

```bash
sudo -u postgres mkdir -p /var/lib/postgresql/.ssh
sudo -u postgres chmod 0700 /var/lib/postgresql/.ssh
sudo -u postgres ssh-keygen -t ed25519 -N "" \
  -f /var/lib/postgresql/.ssh/id_ed25519 -C "postgres@$(hostname)"
sudo -u postgres ssh-copy-id -i /var/lib/postgresql/.ssh/id_ed25519.pub postgres@ryzen9
sudo -u postgres ssh postgres@ryzen9 "hostname && id"          # PostgreSQL host -> ryzen9
```

On `ryzen9`, as `postgres`:

> **Run on:** ryzen9

```bash
sudo mkdir -p /var/lib/postgresql/.ssh
sudo chmod 0700 /var/lib/postgresql/.ssh
sudo chown postgres:postgres /var/lib/postgresql/.ssh
sudo -u postgres ssh-keygen -t ed25519 -N "" \
  -f /var/lib/postgresql/.ssh/id_ed25519 -C "postgres@ryzen9"
sudo -u postgres ssh-copy-id -i /var/lib/postgresql/.ssh/id_ed25519.pub postgres@<PG_HOST_IP>
sudo -u postgres ssh postgres@<PG_HOST_IP> "hostname && id"   # ryzen9 -> PostgreSQL host
```

#### 9.6.3 `ryzen9` repository host setup

Run on `ryzen9` (Ubuntu). `ryzen9` only needs `repo1-path`; it does not set `pg1-host` or `pg1-path`, because the PostgreSQL host does the connection.

> **Run on:** ryzen9

```bash
sudo apt-get install -y pgbackrest

sudo mkdir -p /etc/pgbackrest
sudo tee /etc/pgbackrest/pgbackrest.conf > /dev/null << 'EOF'
[global]
repo1-path=/stale-storage/share-stalestorage/pgbackrest_backups
log-path=/var/log/pgbackrest
spool-path=/var/spool/pgbackrest

[<hostname>]
EOF
sudo chmod 755 /etc/pgbackrest/
sudo chmod 644 /etc/pgbackrest/pgbackrest.conf

# Repo directory, owned by postgres
sudo mkdir -p /stale-storage/share-stalestorage/pgbackrest_backups
sudo chown postgres:postgres /stale-storage/share-stalestorage/pgbackrest_backups
sudo chmod 0755 /stale-storage/share-stalestorage/pgbackrest_backups

# Named group ACL: pgbackrest's chmod calls do not remove named group entries.
sudo groupadd pgbackup-readers
sudo usermod -aG pgbackup-readers <your-user>      # repeat for other users as needed
sudo setfacl -R    -m g:pgbackup-readers:rx /stale-storage/share-stalestorage/pgbackrest_backups
sudo setfacl -R -d -m g:pgbackup-readers:rx /stale-storage/share-stalestorage/pgbackrest_backups

# Log and spool directories
sudo install -d -o postgres -g postgres -m 0750 /var/log/pgbackrest /var/spool/pgbackrest
```

Replace `<hostname>` with the stanza name used by the PostgreSQL host. The empty section tells the `ryzen9` side which stanza it serves.

Do not run `stanza-create` on `ryzen9`. Run it from the PostgreSQL host (section 9.9.2).

### 9.6b Method 6: SFTP to `ryzen9` (pgbackrest on the PostgreSQL host only)

The repo is on `ryzen9` at `/stale-storage/ftp-stalestorage/pgbackrest`. pgBackRest connects with SFTP over SSH and reads and writes files directly. Nothing extra runs on `ryzen9` except the OpenSSH server. This differs from method 3 (section 9.6), which runs a pgbackrest process on `ryzen9`, so the two hosts do not need matching pgbackrest versions.

Server setup on `ryzen9` (user `pgbackrest-sftp`, folder, sshd rules, firewall): [Linux-Learning/Fresh-Linux-OS-Setup/Sofwares-n-Config.md](../../../Linux-Learning/Fresh-Linux-OS-Setup/Sofwares-n-Config.md), section "SFTP server for pgBackRest repo (ryzen9, Ubuntu)".

Requirements:

- `libssh2` on the PostgreSQL host. On RHEL/CentOS 9 with PGDG, the package is `pgdg-libssh2` (`sudo dnf install -y pgdg-libssh2`); it is installed automatically with pgbackrest from PGDG. Check with `ldd $(command -v pgbackrest) | grep ssh`, which must show `libssh2.so.1`.
- Name resolution for `ryzen9` on the PostgreSQL host (or use the IP `192.168.100.1` in the config).

#### 9.6b.1 Client key

> **Run on:** PostgreSQL host (container shell as `root`)

```bash
install -d -m 0700 -o postgres -g postgres /var/lib/pgsql/.ssh
su -s /bin/sh postgres -c 'ssh-keygen -t ed25519 -N "" -f /var/lib/pgsql/.ssh/id_ed25519_pgbackrest -C "postgres@$(hostname) pgbackrest"'
cat /var/lib/pgsql/.ssh/id_ed25519_pgbackrest.pub
```

Paste the printed `.pub` line into `/etc/ssh/authorized_keys/pgbackrest-sftp` on `ryzen9`, as shown in the Sofwares section.

The private key stays on the PostgreSQL host, mode `0600`, owned by `postgres`. Do not copy it to another machine.

#### 9.6b.2 Trust the ryzen9 host key

> **Run on:** PostgreSQL host (container shell as `root`)

Compare the fingerprint with the one `ryzen9` prints in step 8 of the Sofwares section before you accept it:

```bash
su -s /bin/sh postgres -c 'ssh-keyscan -t ed25519 192.168.100.1 >> /var/lib/pgsql/.ssh/known_hosts'
su -s /bin/sh postgres -c 'ssh-keygen -lf /var/lib/pgsql/.ssh/known_hosts'
chmod 0600 /var/lib/pgsql/.ssh/known_hosts
```

The fingerprint from `ssh-keygen -lf` must match the one on `ryzen9`. Check that before continuing.

#### 9.6b.3 PostgreSQL host config

> **Run on:** PostgreSQL host

```ini
[global]
repo1-type=sftp
repo1-sftp-host=192.168.100.1
repo1-sftp-host-user=pgbackrest-sftp
repo1-sftp-private-key-file=/var/lib/pgsql/.ssh/id_ed25519_pgbackrest
repo1-sftp-host-key-check-type=strict
repo1-path=/stale-storage/ftp-stalestorage/pgbackrest
```

Use the common `[global]` block from section 9.3 for the other shared settings. Do not set `repo1-host` or `repo1-type=posix` with this method. Confirm the option names with `pgbackrest help --all` on your version.

#### 9.6b.4 Stanza and first backup

> **Run on:** PostgreSQL host, as `postgres`

```bash
pgbackrest --stanza=<hostname> stanza-create
pgbackrest --stanza=<hostname> check
pgbackrest --stanza=<hostname> --type=full backup
pgbackrest --stanza=<hostname> info
```

Use the PostgreSQL host name as the stanza, as in section 9.1. In a replication pair, the stanza is the primary's name on both nodes (see the replication guide).

#### 9.6b.5 Troubleshooting

| Symptom | Check |
| ------- | ----- |
| `Permission denied (publickey)` | The `.pub` line is in `/etc/ssh/authorized_keys/pgbackrest-sftp` on `ryzen9`. Run `sudo sshd -T -C user=pgbackrest-sftp,host=ryzen9,addr=192.168.100.1` and confirm `forcecommand internal-sftp`. |
| `Host key verification failed` | `known_hosts` on the PostgreSQL host does not match `ryzen9`. Repeat 9.6b.2 after checking the fingerprint. |
| `Connection refused` or timeout from a container | The firewall on `ryzen9` allows port 22 from `172.18.0.0/16` (Sofwares section). |
| Write errors | `ls -ld /stale-storage/ftp-stalestorage/pgbackrest` on `ryzen9` must show owner `pgbackrest-sftp`. |

#### 9.6b.6 Verification (method 6)

Run on the PostgreSQL host:

```bash
stat -c '%a %U:%G %n' /var/lib/pgsql/.ssh/id_ed25519_pgbackrest          # 600 postgres:postgres
ssh-keygen -lf /var/lib/pgsql/.ssh/id_ed25519_pgbackrest.pub             # the key that is in ryzen9 authorized_keys
su -s /bin/sh postgres -c 'ssh-keygen -F 192.168.100.1 -f /var/lib/pgsql/.ssh/known_hosts' >/dev/null && echo KNOWN-HOST-OK   # KNOWN-HOST-OK
su -s /bin/sh postgres -c 'sftp -b - -i /var/lib/pgsql/.ssh/id_ed25519_pgbackrest pgbackrest-sftp@192.168.100.1' <<< 'ls pgbackrest'   # lists the repo folder
su -s /bin/sh postgres -c 'ssh -i /var/lib/pgsql/.ssh/id_ed25519_pgbackrest -o BatchMode=yes pgbackrest-sftp@192.168.100.1 echo SHELL' || echo SHELL-REFUSED   # SHELL-REFUSED
su -s /bin/sh postgres -c 'pgbackrest --stanza=<hostname> check'          # exit 0
su -s /bin/sh postgres -c 'pgbackrest --stanza=<hostname> info'           # lists the stanza and its backups
```

Server-side checks (sshd rules, folder owner, firewall) are in `Linux-Learning/Fresh-Linux-OS-Setup/Sofwares-n-Config.md` ("Verify the SFTP server").

### 9.7 Method 4: S3 with access key and secret key

Create the bucket and an IAM user (`pgbackrest-user`) with this policy. Replace `mys3bucketname` with your bucket name. The policy limits access to the `pgbackrest/` prefix:

> **Run on:** AWS console (paste the JSON, do not run it in a shell)

```json
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Effect": "Allow",
            "Action": ["s3:ListBucket"],
            "Resource": "arn:aws:s3:::mys3bucketname",
            "Condition": {
                "StringLike": {
                    "s3:prefix": ["pgbackrest", "pgbackrest/*"]
                }
            }
        },
        {
            "Effect": "Allow",
            "Action": ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"],
            "Resource": "arn:aws:s3:::mys3bucketname/pgbackrest/*"
        }
    ]
}
```

Save the policy as `pgbackrest-s3-policy` and attach it to the user. In the bucket, enable SSE-S3 encryption and keep Block Public Access on.

Repo lines for `/etc/pgbackrest/pgbackrest.conf`. The secret key is kept in this file, as agreed, and the file is mode `0600`:

> **Run on:** PostgreSQL host

```ini
[global]
repo1-type=s3
repo1-s3-bucket=<BUCKET>
repo1-s3-endpoint=s3.<REGION>.amazonaws.com
repo1-s3-region=<REGION>
repo1-s3-uri-style=path
repo1-path=/pgbackrest
repo1-s3-key=<AWS_ACCESS_KEY_ID>
repo1-s3-key-secret=<AWS_SECRET_ACCESS_KEY>
```

Example: `<REGION>` = `ap-south-1`, `<BUCKET>` = `mys3bucketname`.

### 9.8 Method 5: S3 with IAM Roles Anywhere (no stored keys)

The PostgreSQL host gets short-lived credentials from an X.509 certificate. No access key or secret is stored.

#### 9.8.1 AWS objects

1. **Trust anchor:** IAM → Roles Anywhere → Trust anchors → Create. Use an AWS Private CA, or upload your own CA certificate (`ca.crt`) as an external bundle. Note the ARN as `TRUST_ANCHOR_ARN`.
2. **Role:** IAM → Roles → Create role → Custom trust policy. Replace `<TRUST_ANCHOR_ARN>` and list each PostgreSQL host name in the `x509Subject/CN` array. Attach `pgbackrest-s3-policy` (section 9.7) and name the role `pgbackrest-onprem-role`. Note the ARN as `ROLE_ARN`.

> **Run on:** AWS console (paste the JSON, do not run it in a shell)

```json
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Effect": "Allow",
            "Principal": {"Service": "rolesanywhere.amazonaws.com"},
            "Action": ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"],
            "Condition": {
                "ArnEquals": {"aws:SourceArn": "<TRUST_ANCHOR_ARN>"},
                "StringEquals": {
                    "aws:PrincipalTag/x509Subject/CN": ["sqlred", "pgnode02"]
                }
            }
        }
    ]
}
```

The CN list must match the hostnames (stanza names) in use. Add an entry for each new PostgreSQL host.

3. **Profile:** IAM → Roles Anywhere → Profiles → Create. Name it `pgbackrest-profile`, attach `pgbackrest-onprem-role`, and set the session duration to `3600`. Note the ARN as `PROFILE_ARN`.

#### 9.8.2 Certificates

Create your own CA with OpenSSL. The steps are in the Linux-Learning repo, `Fresh-Linux-OS-Setup/Sofwares-n-Config.md` ("Create your own CA with OpenSSL").

Issue one client certificate per PostgreSQL host. Run this on the admin machine, not on the database host:

> **Run on:** Admin workstation

```bash
NODE=sqlred   # the PostgreSQL host name (= stanza name)

cat > client-ext.cnf <<'EOF'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=clientAuth
EOF

openssl req -new -newkey rsa:2048 -nodes -keyout "${NODE}.key" -out "${NODE}.csr" -subj "/CN=${NODE}"
openssl x509 -req -in "${NODE}.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days 365 -sha256 -extfile client-ext.cnf -out "${NODE}.crt"
openssl verify -CAfile ca.crt "${NODE}.crt"
```

Copy `${NODE}.crt`, `${NODE}.key`, and `ca.crt` to the PostgreSQL host. Never copy `ca.key`:

> **Run on:** PostgreSQL host

```bash
sudo install -d -o postgres -g postgres -m 0700 /etc/pgbackrest/certs
sudo cp "${NODE}.crt" "${NODE}.key" ca.crt /etc/pgbackrest/certs/
sudo chown -R postgres:postgres /etc/pgbackrest/certs
sudo chmod 600 "/etc/pgbackrest/certs/${NODE}.key"
```

Certificates expire after 365 days. Renew them before they do.

#### 9.8.3 Software on the PostgreSQL host

> **Run on:** PostgreSQL host

```bash
curl -fsSL https://awscli.amazonaws.com/v2/install.sh | sudo bash -s -- --system
sudo curl -o /usr/local/bin/aws_signing_helper \
  https://rolesanywhere.amazonaws.com/releases/1.8.6/X86_64/Linux/Amzn2023/aws_signing_helper
sudo chmod 0755 /usr/local/bin/aws_signing_helper
aws_signing_helper version
```

The helper is also on the [rolesanywhere credential-helper releases page](https://github.com/aws/rolesanywhere-credential-helper/releases).

Create the `pgbackrest` AWS profile in the `postgres` user's `~/.aws/config`. The `credential_process` line must be **one line**, because AWS config files do not support `\` continuation:

> **Run on:** PostgreSQL host

```bash
PG_HOME=$(getent passwd postgres | cut -d: -f6)
sudo -u postgres install -d -m 0700 "${PG_HOME}/.aws"
sudo tee "${PG_HOME}/.aws/config" > /dev/null <<EOF
[profile pgbackrest]
region = <REGION>
credential_process = /usr/local/bin/aws_signing_helper credential-process --certificate /etc/pgbackrest/certs/<NODE>.crt --private-key /etc/pgbackrest/certs/<NODE>.key --trust-anchor-arn <TRUST_ANCHOR_ARN> --profile-arn <PROFILE_ARN> --role-arn <ROLE_ARN>
EOF
sudo chown postgres:postgres "${PG_HOME}/.aws/config"
sudo chmod 600 "${PG_HOME}/.aws/config"

sudo -u postgres aws sts get-caller-identity --profile pgbackrest
```

pgBackRest does not run `credential_process` itself, so use a wrapper. Create `/usr/local/bin/pgbackrest-s3.sh`:

> **Run on:** PostgreSQL host

```bash
sudo tee /usr/local/bin/pgbackrest-s3.sh > /dev/null <<'EOF'
#!/bin/bash
set -euo pipefail
eval "$(aws configure export-credentials --profile pgbackrest --format env)"
exec pgbackrest "$@"
EOF
sudo chmod 755 /usr/local/bin/pgbackrest-s3.sh
```

Repo lines for `/etc/pgbackrest/pgbackrest.conf`. There are no key lines:

> **Run on:** PostgreSQL host

```ini
[global]
repo1-type=s3
repo1-s3-bucket=<BUCKET>
repo1-s3-endpoint=s3.<REGION>.amazonaws.com
repo1-s3-region=<REGION>
repo1-s3-uri-style=path
repo1-path=/pgbackrest
```

Every pgBackRest command for this method runs through the wrapper, as `postgres`, including the scheduled jobs. Credentials last one hour, and each run fetches new ones:

> **Run on:** PostgreSQL host

```bash
sudo -u postgres /usr/local/bin/pgbackrest-s3.sh --stanza=<hostname> stanza-create
```

In the rest of this document, replace `pgbackrest` with `/usr/local/bin/pgbackrest-s3.sh` when you use method 5.

### 9.9 WAL archiving, stanza, backups, and schedule

#### 9.9.1 Enable archiving

Add these lines to a file in `conf.d` (`/var/lib/pgsql/<ver>/data/conf.d/dba.conf` on RHEL, or `/etc/postgresql/<ver>/<cluster>/conf.d/dba.conf` on Ubuntu). This requires `include_dir = 'conf.d'` in `postgresql.conf`; see [section 4](04-config-sources.md) for the include order:

> **Run on:** PostgreSQL host

```conf
wal_level = replica
archive_mode = on
archive_command = 'pgbackrest --stanza=<hostname> archive-push %p'
restore_command = 'pgbackrest --stanza=<hostname> archive-get %f %p'
archive_timeout = 60
```

For method 5, use the wrapper instead:

> **Run on:** PostgreSQL host

```conf
archive_command = '/usr/local/bin/pgbackrest-s3.sh --stanza=<hostname> archive-push %p'
```

`archive_mode` and `wal_level` need a restart:

> **Run on:** PostgreSQL host

```bash
sudo systemctl restart postgresql      # or postgresql@<ver>-<cluster>
```

Confirm:

> **Run on:** PostgreSQL host

```sql
SHOW archive_mode;
SHOW archive_command;
SELECT pg_is_in_recovery();   -- must be f on the primary
```

Settings in `postgresql.auto.conf` (from `ALTER SYSTEM`) override `conf.d`. Keep these three settings in one place.

#### 9.9.2 Stanza, check, first backup

For a new repo:

> **Run on:** PostgreSQL host

```bash
sudo -u postgres pgbackrest --stanza=<hostname> stanza-create
sudo -u postgres pgbackrest --stanza=<hostname> check
sudo -u postgres pgbackrest --stanza=<hostname> --type=full backup
sudo -u postgres pgbackrest --stanza=<hostname> info
```

If the repo already has a stanza with this name from another cluster, compare the system identifiers first:

> **Run on:** PostgreSQL host

```bash
sudo -u postgres pg_controldata <data_dir> | grep -i 'system identifier'
sudo -u postgres pgbackrest --stanza=<hostname> info
```

- Same system ID: run `check`.
- Different, and the old backups are still needed: `stanza-upgrade`, or use a new stanza name.
- Different, and the old backups are disposable: `stop`, `stanza-delete --force`, then `stanza-create`. This deletes that stanza's backups from the repo.

#### 9.9.3 Schedule

Add `/etc/cron.d/pgbackrest` (times are local):

> **Run on:** PostgreSQL host

```cron
30 1 * * 0    postgres pgbackrest --stanza=<hostname> --type=full backup
30 1 * * 1-6  postgres pgbackrest --stanza=<hostname> --type=diff backup
0  6 * * *    postgres pgbackrest --stanza=<hostname> check
```

For method 5, replace `pgbackrest` with `/usr/local/bin/pgbackrest-s3.sh`.

#### 9.9.4 Routine commands

> **Run on:** PostgreSQL host

```bash
sudo -u postgres pgbackrest --stanza=<hostname> info
sudo -u postgres pgbackrest --stanza=<hostname> info --output=json     # for scripts and exporters
sudo -u postgres pgbackrest --stanza=<hostname> --type=incr backup
sudo -u postgres pgbackrest --stanza=<hostname> expire
sudo -u postgres pgbackrest --stanza=<hostname> verify
```

Archiving health:

> **Run on:** PostgreSQL host

```sql
SELECT archived_count, last_archived_wal, last_archived_time,
       failed_count, last_failed_wal, last_failed_time
FROM pg_stat_archiver;
```

`archived_count` should rise and `last_failed_time` should stay the same.

### 9.10 Restore

Test restores on a scratch host or in a maintenance window. A backup that has never been restored is unproven.

Latest state (stop PostgreSQL first):

> **Run on:** PostgreSQL host

```bash
sudo systemctl stop postgresql
sudo -u postgres pgbackrest --stanza=<hostname> --delta restore
sudo systemctl start postgresql
```

Point-in-time:

> **Run on:** PostgreSQL host

```bash
sudo systemctl stop postgresql
sudo -u postgres pgbackrest --stanza=<hostname> --delta --type=time \
  --target="2026-11-01 16:00:00+05:30" --target-action=promote restore
sudo systemctl start postgresql
```

Restore a backup set to a temporary directory and start it on another port:

> **Run on:** PostgreSQL host

```bash
sudo -u postgres pgbackrest --stanza=<hostname> --pg1-path=/tmp/pgsql --set=<backup-label> restore
/usr/pgsql-<ver>/bin/pg_ctl -D /tmp/pgsql -o "-p 5431" start
/usr/pgsql-<ver>/bin/pg_ctl -D /tmp/pgsql stop
```

Notes:

- Do not use `--type=standby` unless you are building a replica. It creates `standby.signal`, and the server stays read-only until promoted.
- After a restore, `SELECT pg_is_in_recovery();` must return `f` before applications write.

### 9.10.1 Build a streaming standby from the primary's repo

Use this when a standby is built from the primary's stanza. Both nodes must use the same stanza name and the same `repo1-path` (section 9.5 or 9.6). The stanza is the primary's host name.

> **Run on:** standby PostgreSQL host, as `postgres`, after its data directory is empty and PostgreSQL is stopped.

```bash
pgbackrest --stanza=<primary-hostname> --type=standby restore
```

- `--type=standby` creates `standby.signal`.
- Do not put `primary_conninfo` in `postgresql.auto.conf` through `--recovery-option`. Put it in a `conf.d` file. The replication guide shows where.
- Run `stanza-create` only on the primary. The standby never runs it.

### 9.11 Delete a stanza

> **Run on:** PostgreSQL host

```bash
sudo -u postgres pgbackrest --stanza=<hostname> stop
sudo -u postgres pgbackrest --stanza=<hostname> stanza-delete --force
```

### 9.12 Second repository (off-host copy)

The repo on `ryzen9` shares a host with the VMs. Add a second repo for an off-host copy:

> **Run on:** PostgreSQL host

```ini
[global]
repo2-type=s3
repo2-s3-bucket=<BUCKET>
repo2-s3-endpoint=s3.<REGION>.amazonaws.com
repo2-s3-region=<REGION>
repo2-s3-uri-style=path
repo2-path=/pgbackrest
repo2-s3-key=<AWS_ACCESS_KEY_ID>
repo2-s3-key-secret=<AWS_SECRET_ACCESS_KEY>
repo2-retention-full=2
repo2-retention-diff=7
```

Then run commands with `--repo=2` to target it, for example `pgbackrest --stanza=<hostname> --repo=2 backup`.

### 9.13 Troubleshooting

| Symptom | Likely cause | Fix |
| ------- | ------------ | --- |
| `Permission denied` creating a directory in the repo (method 2) | Repo folder on `ryzen9` is not group-writable, or the `pgbackrest` user is not in `sambashare` | See section 9.5.4 |
| `ArchiveMismatchError ... unable to find a valid repository` | The stanza belongs to a different system ID | Compare `pg_controldata` with `pgbackrest info`, then use `stanza-upgrade` or a new stanza (section 9.9.2) |
| `check` waits for a WAL segment | `archive_command` is failing | Read `pg_stat_archiver`, then run `pgbackrest --stanza=<hostname> --log-level-console=detail archive-push <wal file>` by hand |
| Remote process protocol error (method 3) | pgbackrest versions differ between hosts | Make both `pgbackrest version` outputs identical |
| `pg_is_in_recovery()` returns `t` unexpectedly | A leftover `standby.signal` or `recovery.signal` | Remove the file and restart, or run `SELECT pg_promote();` if you are sure no other primary exists |
| `Stale file handle` after a host reboot (method 2) | Dead CIFS session | `sudo umount -l /mnt/pgbackrest-repo && sudo mount -a` |
| Share not mounted at boot (method 2) | Network not up yet | Keep `_netdev` and `x-systemd.automount` in `/etc/fstab` |
| Method 5 `unable to use cert store signer on linux` | `credential_process` was split across lines | Put the whole `credential_process` value on one line |

Useful diagnostics:

> **Run on:** PostgreSQL host

```bash
sudo -u postgres pgbackrest --stanza=<hostname> info
tail -n 50 /var/log/pgbackrest/<hostname>-archive-push-async.log
mount | grep pgbackrest-repo        # method 2
```

### 9.14 Patroni clusters

The repo and stanza are set up once on the standalone server. When Patroni is added, the replicas reuse the same repo.

Archive and restore settings go in `patroni.yml` under `bootstrap.dcs.postgresql.parameters`, so Patroni applies them to every node:

> **Run on:** Patroni config (`patroni.yml`, applied through the DCS)

```yaml
bootstrap:
  dcs:
    postgresql:
      parameters:
        archive_mode: "on"
        archive_command: "pgbackrest --stanza=<hostname> archive-push %p"
        restore_command: "pgbackrest --stanza=<hostname> archive-get %f %p"
```

- **Stanza name:** keep the name of the host the cluster started from (the original standalone). Replicas do not create a new stanza, so the repo stays under one folder.
- **Each replica** needs the same `[global]` block as the primary, with its own `pg1-path` and `pg1-port`. For method 3, each replica needs the SSH key exchange from section 9.6.2 with `ryzen9`. For method 2, each replica mounts the same CIFS share (section 9.5).
- **Same pgbackrest version** on the primary, every replica, and `ryzen9` (method 3).
- **Run backups from the leader only** (recommended): `patronictl -c /etc/patroni/patroni.yml list` shows which node is the leader.

Patroni and replicas only receive these settings from the DCS. Keep the values the same on every node.

### 9.15 Where this is used

- Standalone PostgreSQL on a KVM VM: methods 2 or 5, stanza = VM host name.
- Docker or Podman containers: methods 1, 2, 4, or 5. Method 3 does not work because it needs bidirectional SSH for the `postgres` user.
- Patroni clusters: see section 9.14. The runbook for converting a standalone server is in `playbook-convert-standalone-2-patroni-cluster/`.

Reference: [book--learn-postgres/chp15-backup-and-restore.md](../../book--learn-postgres/chp15-backup-and-restore.md) for logical and physical backups outside pgBackRest.
