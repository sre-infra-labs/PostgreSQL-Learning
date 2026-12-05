# 🚀 Setup AWS S3 for pgBackRest Backups

This guide covers backing up an **on-prem** PostgreSQL server to S3 with pgBackRest. Two authentication methods are described:

- **Method 1:** IAM user with access key & secret key (static, long-lived keys stored on the server).
- **Method 2:** IAM Roles Anywhere with X.509 certificates (no access key or secret stored; the server gets short-lived credentials).

Steps 1 and 2 are required for both methods.

## Variables

Set these once in your shell and reuse them in every command below. The config files and commands use `${VARIABLE}` references, so changing a value here updates everything.

| Variable | Example | Used for |
| -------- | ------- | -------- |
| `BUCKET` | `mys3bucketname` | S3 bucket name |
| `REGION` | `ap-south-1` | AWS region for bucket, endpoint, and profile |
| `REPO_PATH` | `pgbackrest` | Folder inside the bucket |
| `STANZA` | `mydb` | pgBackRest stanza name |
| `NODE` | `sqlred` | Node name: certificate file names and CN (Method 2) |
| `PGBR_CONF` | `/etc/pgbackrest/pgbackrest.conf` | pgBackRest config path (RHEL/CentOS: `/etc/pgbackrest/pgbackrest.conf`; Debian/Ubuntu: `/etc/pgbackrest.conf`) |
| `TRUST_ANCHOR_ARN` | `arn:aws:rolesanywhere:...` | Method 2: copied from the console in step 3.1 |
| `PROFILE_ARN` | `arn:aws:rolesanywhere:...` | Method 2: copied from the console in step 3.3 |
| `ROLE_ARN` | `arn:aws:iam::...:role/pgbackrest-onprem-role` | Method 2: copied from the console in step 3.2 |

```bash
export BUCKET=mys3bucketname
export REGION=ap-south-1
export REPO_PATH=pgbackrest
export STANZA=mydb
export NODE=sqlred
export PGBR_CONF=/etc/pgbackrest/pgbackrest.conf
export TRUST_ANCHOR_ARN="arn:aws:rolesanywhere:ap-south-1:<ACCOUNT_ID>:trust-anchor/<ID>"
export PROFILE_ARN="arn:aws:rolesanywhere:ap-south-1:<ACCOUNT_ID>:profile/<ID>"
export ROLE_ARN="arn:aws:iam::<ACCOUNT_ID>:role/pgbackrest-onprem-role"
```

> The AWS console, IAM policy JSON, and AWS CLI config files do not expand shell variables. Use the literal values there. The config files in this guide are written with `tee` heredocs, so the variables are expanded when the file is created.

## 1️⃣ Create S3 Bucket

1. Log in to the **AWS Management Console** and go to **S3**.
2. Click **Create bucket** and set:
   - **Bucket name:** `${BUCKET}`
   - **Region:** `${REGION}` (closest to your DB servers, e.g., `ap-south-1` for Mumbai).
   - **Block Public Access:** ✅ Keep enabled.
   - **Bucket Versioning:** Optional (recommended).
   - **Encryption:** ✅ Enable SSE-S3.

Your S3 path will be:

```text
s3://${BUCKET}/${REPO_PATH}/
```

## 2️⃣ Create IAM Policy

Go to **IAM → Policies → Create Policy** and use this JSON. Replace `mys3bucketname` with your `BUCKET` value. It limits access to the `pgbackrest/` prefix of the bucket:

```json
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Effect": "Allow",
            "Action": [
                "s3:ListBucket"
            ],
            "Resource": "arn:aws:s3:::mys3bucketname",
            "Condition": {
                "StringLike": {
                    "s3:prefix": [
                        "pgbackrest",
                        "pgbackrest/*"
                    ]
                }
            }
        },
        {
            "Effect": "Allow",
            "Action": [
                "s3:PutObject",
                "s3:GetObject",
                "s3:DeleteObject"
            ],
            "Resource": "arn:aws:s3:::mys3bucketname/pgbackrest/*"
        }
    ]
}
```

Save the policy as **`pgbackrest-s3-policy`**.

## 3️⃣ Choose an Authentication Method

| Method | Credentials on server | Best for |
| ------ | --------------------- | -------- |
| **Method 1:** Access key & secret | Long-lived keys | Quick setup, simple testing |
| **Method 2:** IAM Roles Anywhere | Certificate only; temporary credentials generated on demand | Production on-prem servers |

---

### Method 1: Access Key & Secret Key

#### 3.1 Create IAM User

1. Go to **IAM → Users → Add user**.
2. Set the username to **`pgbackrest-user`**.
3. Create an access key and choose the use case **Application running outside AWS** (or **Command Line Interface (CLI)**). The console also suggests IAM Roles Anywhere as an alternative; see Method 2 below.
4. Attach the **`pgbackrest-s3-policy`** policy.
5. Save the **Access Key ID** and **Secret Access Key**.

#### 3.2 Configure pgBackRest with Keys

On each PostgreSQL node, create the pgBackRest config file (`$PGBR_CONF`). Replace the two `<YOUR_...>` placeholders with your keys:

```bash
sudo tee "$PGBR_CONF" > /dev/null <<EOF
[global]
repo1-type=s3
repo1-s3-bucket=${BUCKET}
repo1-s3-endpoint=s3.${REGION}.amazonaws.com
repo1-s3-region=${REGION}
repo1-s3-uri-style=path
repo1-path=/${REPO_PATH}
repo1-s3-key=<YOUR_AWS_ACCESS_KEY_ID>
repo1-s3-key-secret=<YOUR_AWS_SECRET_ACCESS_KEY>
EOF
```

#### 3.3 Security Best Practices for Keys

Avoid storing keys in `pgbackrest.conf`. Instead, use one of the following:

- **AWS credentials file:** `~/.aws/credentials`
- **Environment variables:**

  ```bash
  export AWS_ACCESS_KEY_ID=xxxx
  export AWS_SECRET_ACCESS_KEY=xxxx
  ```

---

### Method 2: IAM Roles Anywhere (No Access Key or Secret)

IAM Roles Anywhere lets an on-prem server assume an IAM role by presenting an X.509 certificate issued by a CA you trust. The server receives temporary credentials that expire automatically; no access key or secret is created.

#### 3.1 Create a Trust Anchor (Roles Anywhere)

1. Go to **IAM → Roles Anywhere → Trust anchors → Create trust anchor**.
2. Choose one of:
   - **AWS Certificate Manager Private CA** (if you already use one), or
   - **External certificate bundle** (upload your own CA certificate, PEM format).
3. Name it, for example `onprem-labnetwork-ca`, and save. Note the **Trust anchor ARN** and set `TRUST_ANCHOR_ARN`.

#### 3.2 Create the IAM Role

1. Go to **IAM → Roles → Create role**.
2. Select **Custom trust policy** and use the following. Replace `<TRUST_ANCHOR_ARN>` with the value of `$TRUST_ANCHOR_ARN`, and list every node name (`NODE` value) in the `x509Subject/CN` array:

   ```json
   {
       "Version": "2012-10-17",
       "Statement": [
           {
               "Effect": "Allow",
               "Principal": {
                   "Service": "rolesanywhere.amazonaws.com"
               },
               "Action": [
                   "sts:AssumeRole",
                   "sts:TagSession",
                   "sts:SetSourceIdentity"
               ],
               "Condition": {
                   "ArnEquals": {
                       "aws:SourceArn": "<TRUST_ANCHOR_ARN>"
                   },
                   "StringEquals": {
                       "aws:PrincipalTag/x509Subject/CN": [
                           "sqlred",
                           "pgnode02"
                       ]
                   }
               }
           }
       ]
   }
   ```

   The `x509Subject/CN` condition limits the role to certificates whose common name matches a node in the list. Each entry is the `NODE` value you used in step 3.5. Add a new entry for each new DB node. This resolves the console's over-permissive warning.

3. Attach the **`pgbackrest-s3-policy`** policy created in step 2.
4. Name the role **`pgbackrest-onprem-role`** and note its **Role ARN** (set `ROLE_ARN`).

#### 3.3 Create a Roles Anywhere Profile

1. Go to **IAM → Roles Anywhere → Profiles → Create profile**.
2. Name it **`pgbackrest-profile`**, attach the **`pgbackrest-onprem-role`** role, and set the session duration to `3600` seconds.
3. Note the **Profile ARN** (set `PROFILE_ARN`).

#### 3.4 Create Your Own CA with OpenSSL

Following instructions on [Linux-Learning/Fresh-Linux-OS-Setup/Sofwares-n-Config.md](https://github.com/sre-infra-labs/Linux-Learning/blob/main/Fresh-Linux-OS-Setup/Sofwares-n-Config.md#create-your-own-ca-with-openssl-for-future-uses-like-in-cockpit-pgbackrest-backups-etc)

Upload only `ca.crt` (the public certificate) to IAM Roles Anywhere in step 3.1, choosing **External certificate bundle**.

#### 3.5 Issue a Certificate for Each DB Node

Create a unique certificate per server, signed by your CA. Run this on the admin machine. `NODE` must be set (see Variables):

```bash
# Extensions required for a client certificate used by Roles Anywhere
cat > client-ext.cnf <<'EOF'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=clientAuth
EOF

openssl req -new -newkey rsa:2048 -nodes \
  -keyout "${NODE}.key" -out "${NODE}.csr" \
  -subj "/CN=${NODE}"

openssl x509 -req -in "${NODE}.csr" \
  -CA ca.crt -CAkey ca.key -CAcreateserial \
  -days 365 -sha256 -extfile client-ext.cnf \
  -out "${NODE}.crt"

# Check the chain
openssl verify -CAfile ca.crt "${NODE}.crt"
```

Copy the certificate, key, and CA certificate to the DB node. Do **not** copy `ca.key` to the DB node:

```bash
sudo mkdir -p /etc/pgbackrest/certs
sudo cp "${NODE}.crt" "${NODE}.key" ca.crt /etc/pgbackrest/certs/
sudo chown -R postgres:postgres /etc/pgbackrest/certs
sudo chmod 600 "/etc/pgbackrest/certs/${NODE}.key"
```

> Certificates expire (here, after 365 days). Set a reminder to renew them before expiry.

#### 3.6 Install the [AWS CLI tools](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) & [AWS Signing Helper](https://docs.aws.amazon.com/rolesanywhere/latest/userguide/credential-helper.html)

Install `aws_signing_helper` on each DB node from the [aws-roles-anywhere-credential-helper releases](https://github.com/aws/rolesanywhere-credential-helper/releases), then verify:

```bash
curl -fsSL https://awscli.amazonaws.com/v2/install.sh | sudo bash -s -- --system

sudo curl -o /usr/local/bin/aws_signing_helper \
  https://rolesanywhere.amazonaws.com/releases/1.8.6/X86_64/Linux/Amzn2023/aws_signing_helper

sudo chmod 0755 /usr/local/bin/aws_signing_helper

aws_signing_helper version
```

#### 3.7 Configure an AWS CLI Profile

On each DB node, create the `pgbackrest` profile in the `postgres` user's `~/.aws/config`. The variables are expanded when the file is written, so the config contains literal values:

```bash
PG_HOME=$(getent passwd postgres | cut -d: -f6)
sudo -u postgres mkdir -p "${PG_HOME}/.aws"

sudo tee "${PG_HOME}/.aws/config" > /dev/null <<EOF
[profile pgbackrest]
region = ${REGION}
credential_process = /usr/local/bin/aws_signing_helper credential-process --certificate /etc/pgbackrest/certs/${NODE}.crt --private-key /etc/pgbackrest/certs/${NODE}.key --trust-anchor-arn ${TRUST_ANCHOR_ARN} --profile-arn ${PROFILE_ARN} --role-arn ${ROLE_ARN}
EOF

sudo chown postgres:postgres "${PG_HOME}/.aws/config"
sudo chmod 600 "${PG_HOME}/.aws/config"
```

> AWS config files do not support `\` line continuation. The whole `credential_process` value must be on one line, or the helper receives only the first line's arguments and fails with `unable to use cert store signer on linux`.

Confirm that the server can get credentials (no keys are stored in this file):

```bash
sudo -u postgres aws sts get-caller-identity --profile pgbackrest
sudo -u postgres aws s3 ls "s3://${BUCKET}/${REPO_PATH}/" --recursive --human-readable --summarize --profile pgbackrest
```

The output should show an assumed-role ARN for `pgbackrest-onprem-role`.

#### 3.8 Configure pgBackRest for Roles Anywhere

pgBackRest does not run `credential_process` itself, so use a small wrapper that exports the temporary credentials before calling pgBackRest. Create `/usr/local/bin/pgbackrest-s3.sh`:

```bash
sudo tee /usr/local/bin/pgbackrest-s3.sh > /dev/null <<'EOF'
#!/bin/bash
set -euo pipefail
eval "$(aws configure export-credentials --profile pgbackrest --format env)"
exec pgbackrest "$@"
EOF

sudo chmod 755 /usr/local/bin/pgbackrest-s3.sh
```

On each PostgreSQL node, create the pgBackRest config file. It has no key or secret lines:

```bash
sudo tee "$PGBR_CONF" > /dev/null <<EOF
[global]
repo1-type=s3
repo1-s3-bucket=${BUCKET}
repo1-s3-endpoint=s3.${REGION}.amazonaws.com
repo1-s3-region=${REGION}
repo1-s3-uri-style=path
repo1-path=/${REPO_PATH}
EOF
```

Run all pgBackRest commands through the wrapper, as the `postgres` user:

```bash
sudo -u postgres /usr/local/bin/pgbackrest-s3.sh --stanza=${STANZA} --log-level-console=info stanza-create
```

> Credentials expire after the session duration (1 hour). Because each run fetches fresh credentials, scheduled jobs must also call the wrapper, not `pgbackrest` directly. Example cron entry for the `postgres` user:
>
> ```bash
> 0 2 * * 0 /usr/local/bin/pgbackrest-s3.sh --stanza=mydb --type=full backup
> ```

---

## 4️⃣ Configure PostgreSQL for WAL Archiving

Archiving lets pgBackRest copy WAL segments to S3 as they are produced, which makes point-in-time recovery possible. Run `stanza-create` first (step 1 of section 5, or the Method 2 command in section 3.8), so the stanza exists before archiving starts.

PostgreSQL needs three settings. Set them on the primary server (run as `postgres`). `ALTER SYSTEM` writes them to `postgresql.auto.conf`, and the variables are expanded by your shell before `psql` runs:

```bash
sudo -u postgres psql <<EOF
ALTER SYSTEM SET wal_level = 'replica';
ALTER SYSTEM SET archive_mode = 'on';
ALTER SYSTEM SET archive_command = '/usr/local/bin/pgbackrest-s3.sh --stanza=${STANZA} archive-push %p';
EOF
```

- **Method 2 (Roles Anywhere):** use the wrapper script in `archive_command`, as shown above.
- **Method 1 (access key):** the wrapper isn't needed. Use `archive_command = 'pgbackrest --stanza=${STANZA} archive-push %p'` instead.

Those three settings are stored in `postgresql.auto.conf`. If you prefer to edit `postgresql.conf` directly, run `sudo -u postgres psql -c "SHOW config_file;"` to find it, then add the same three lines using literal values, such as `mydb` instead of `${STANZA}`.

`wal_level` and `archive_mode` only take effect after a restart. Restart PostgreSQL (the service name varies by distribution, for example `postgresql` or `postgresql-16`):

```bash
sudo systemctl restart postgresql
```

Confirm the settings:

```bash
sudo -u postgres psql -c "SHOW wal_level;" -c "SHOW archive_mode;" -c "SHOW archive_command;"
```

Force a WAL switch and check that pgBackRest archived it:

```bash
sudo -u postgres psql -c "SELECT pg_switch_wal();"
pgbackrest --stanza=${STANZA} info
```

For Method 2, run the `info` command through the wrapper: `sudo -u postgres /usr/local/bin/pgbackrest-s3.sh --stanza=${STANZA} info`.

> `archive_command` runs for every WAL segment, so a failing command fills `pg_wal` and eventually stops the database. Check `archive_command` and the PostgreSQL log after any change.

---

## 5️⃣ Test S3 Backup

These steps apply to either method. For Method 2, prefix each command with `/usr/local/bin/pgbackrest-s3.sh` (run as `postgres`).

1. Run `stanza-create` first:

   ```bash
   pgbackrest --stanza=${STANZA} --log-level-console=info stanza-create
   ```

2. Run a full backup:

   ```bash
   pgbackrest --stanza=${STANZA} --type=full backup
   ```

3. Verify in S3:

   ```bash
   aws s3 ls "s3://${BUCKET}/${REPO_PATH}/" --recursive --human-readable --summarize --profile pgbackrest
   ```

---

✅ With this setup, pgBackRest will push backups to:

```text
s3://${BUCKET}/${REPO_PATH}/
```
