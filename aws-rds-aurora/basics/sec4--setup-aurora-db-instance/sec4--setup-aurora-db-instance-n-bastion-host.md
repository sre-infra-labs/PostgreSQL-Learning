# Setup Aurora DB Instance

```mermaid
flowchart LR
  client["psql (your laptop)"]

  subgraph region["Region"]
    subgraph vpc["RDS VPC"]
      subgraph az["Availability Zone - a"]
        subgraph pubA["Public subnet A"]
          bastion["Bastion Host"]
        end
        subgraph privA["Private subnet A"]
          db[("PostgreSQL DB Instance")]
        end
      end
    end
  end

  client --> bastion
  bastion --> db
```

## Pre-existing resources
- VPC
- Subnets
- DB Subnet Group
- Security Groups
- IAM role & instance profiles

### Prerequisites - Create pre-existing resources on floci/aws

```bash
cd /stale-storage/GitHub/Terraform-Learning/tf-aws/tf-module-configure-after-rebuild/

# to deploy on floci
cd envs/floci

# to deploy on real aws
cd envs/aws

terraform apply -auto-approve
```

## Create Aurora PostgreSQL Cluster & Bastion EC2 Host using Terraform

- create aurora postgres cluster & single db instance
- create ec2 bastion host
- attach instance admin profile to ec2 instance

1. Setup the bastion host using Terraform/CFT
2. Configure EC2 instance using ansible playbook
   - install tools
   - configure environment variables in ~/.custom_vars
   - setup ~/.pgpass file
4. Test the setup by connecting to the cluster

### 1. Create aws/floci cloud resources
```bash
# base directory
cd aws-rds-aurora/basics/sec4--setup-aurora-db-instance/

# to deploy on floci
cd envs/floci

# to deploy on real aws
cd envs/aws

# Password comes as variable in ~/.custom_vars
export TF_VAR_db_master_password

# create/destroy resources
terraform init
terraform plan
terraform apply          # type "yes" to create
terraform output         # endpoints, port, database name
```

Remove everything Terraform created:

```bash
cd /tmp/aws/tf
terraform destroy        # type "yes" to delete
```


### 2. Configure Bastion Host using ansible playbook

```bash
cd /stale-storage/GitHub/PostgreSQL-Learning/aws-rds-aurora/basics/sec4--setup-aurora-db-instance

# run playbook
ansible-playbook playbook-configure-bastion-host.yml
```





## AWS CLI on the bastion host

The bastion host runs the AWS CLI with the EC2 instance profile. You don't configure keys on the instance. Use these commands to check the setup and to read the values that `~/.custom_vars` and `~/.pgpass` depend on.

Run them on the bastion (after `ssh`), in a login shell so the environment is loaded:

```bash
ssh ec2-user@<bastion-ip> -i ~/.ssh/<key>.pem
```

### 1. Confirm which identity the instance uses

```bash
aws sts get-caller-identity --output json
```

Expected output: `Account`, `Arn` (an assumed role such as `arn:aws:sts::<account>:assumed-role/<role>-bastion-<region>/i-…`) and `UserId`. If this fails, the instance profile is missing or the endpoint is wrong. Nothing else works until this succeeds.

### 2. Check the region the CLI uses

```bash
echo "$AWS_DEFAULT_REGION"
aws configure get region
```

`AWS_DEFAULT_REGION` comes from `~/.custom_vars`. If the two disagree, fix the environment variable first. A region mismatch makes RDS calls return "not found" instead of an error.

### 3. Read the Aurora cluster endpoints and port

```bash
aws rds describe-db-clusters \
  --db-cluster-identifier "$PG_CLUSTER_ID" \
  --query 'DBClusters[0].{Status:Status,Engine:Engine,EngineVersion:EngineVersion,WriterEndpoint:Endpoint,ReaderEndpoint:ReaderEndpoint,Port:Port,Members:DBClusterMembers[].DBInstanceIdentifier}' \
  --output table
```

What each field is used for:

| Field | Meaning | Used as |
|-------|---------|---------|
| `Endpoint` | Cluster (writer) endpoint. Follows the writer after a failover. | `PGWRITEREP`, `PGHOST` |
| `ReaderEndpoint` | Load-balanced endpoint for read-only instances | `PGREADEREP` |
| `Port` | Port the cluster listens on | `PGPORT` |
| `Members` | Instances in the cluster, with the writer flagged in `IsClusterWriter` | Check before failover tests |

Use the cluster `Endpoint` for normal connections. Do not hard-code an instance endpoint: it stays with one instance and does not follow failover.

### 4. Read one instance's endpoint

```bash
aws rds describe-db-instances \
  --db-instance-identifier "${PG_CLUSTER_ID%-cluster}-node-01" \
  --query 'DBInstances[0].{Status:DBInstanceStatus,Endpoint:Endpoint.Address,Port:Endpoint.Port,Class:DBInstanceClass}' \
  --output table
```

The instance name follows the Terraform naming (`rdsa-postgresql-node-01`). Each instance has its own endpoint and port, which can differ from the cluster port.

### 5. Check the IAM database authentication setting

```bash
aws rds describe-db-clusters \
  --db-cluster-identifier "$PG_CLUSTER_ID" \
  --query 'DBClusters[0].IAMDatabaseAuthenticationEnabled' \
  --output text
```

`False` means the password in `~/.pgpass` is the only way to log in as `master`. `True` would allow `aws rds generate-db-auth-token` as an alternative, but that needs a database user with the `rds_iam` role and an IAM policy with `rds-db:connect`. This setup does not use it.

### 6. Connect with the values from the commands above

```bash
psql -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" -c "select current_user, version();"
```

`PGHOST`, `PGPORT`, `PGUSER` and `PGDATABASE` come from `~/.custom_vars`. The password comes from `~/.pgpass`, so psql does not prompt for it.

### Floci environment

On floci, the same commands run against the floci gateway. `/etc/profile.d/floci.sh` sets `AWS_ENDPOINT_URL`, `AWS_DEFAULT_REGION` and the metadata endpoint. Login shells read that file, and non-login shells do not. Run the commands in a login shell (`bash -l`, or `ssh` into the instance) or the CLI sends floci's fake credentials to real AWS and fails with `InvalidClientTokenId`.

Floci returned the cluster and instance port as 7001 and 7002 on the gateway address (`172.19.0.4`). Check the values with `describe-db-clusters` and `describe-db-instances` rather than assuming them.

### Troubleshooting

| Error | Cause | Fix |
|-------|-------|-----|
| `InvalidClientTokenId` | Floci credentials sent to real AWS, or a non-login shell | Use a login shell, check `/etc/profile.d/floci.sh` |
| `AccessDenied` on `rds:Describe*` | The instance role lacks the RDS permission | Check the role attached to the instance profile |
| Empty `DBClusters` or `DBInstances` | Wrong identifier, wrong region, or floci has no matching resource | Check `$PG_CLUSTER_ID` and `$AWS_DEFAULT_REGION`, then rerun `terraform apply` |
| `psql: could not connect` after the CLI works | Security group or port mismatch | Compare the `Port` from step 3 with `PGPORT` in `~/.custom_vars` |

### Security note

The CloudFormation template above attaches `AdministratorAccess` to the bastion role. Every process on the instance can then call any AWS API. Reduce the role to the RDS and STS actions in this section before using the bastion outside a lab.



