# Setup Aurora DB Instance

> [! NOTE] VPC, Subnets, DB Subnet Group & Security Groups pre-exists for this setup.

## Cloud Formation Template

```yaml
---
##
## Creates Aurora PostgreSQL Cluster
## + May be used for creating the cluster and DB parameter groups
## + Groups not applied to the cluster/instances
## Changelog:
##
## Dependencies:
## + Pre-existing vpc, subnets, db subnet group
## + + Created on /stale-storage/GitHub/Terraform-Learning/tf-aws/tf-module-configure-after-rebuild
##
## This sample code is made available under the MIT-0 license. See the LICENSE file.

AWSTemplateFormatVersion: 2010-09-09
Description: Amazon RDS PostgreSQL Database Cluster Creation

## Parameters
Parameters:
  TemplateName:
    Type: String
    Default: rdsa-postgresql
    Description: Name used for different elements created.

  # This is the VPC Id for the RDS VPC created earlier
  RdsAuroraVPC:
    Type: AWS::EC2::VPC::Id
    Description: Main VPC id

  # Subnet groups for the cluster
  DBSubnetGroup:
    Type: String
    Description: Name of the existing DB Subnet Group for RDS PG

  # Burstable (t3, t4g) and memory optimized (r6g, r6i, r7g) classes, 2 vCPU or more.
  # Availability depends on region and engine version; check the RDS console or
  # describe-orderable-db-instance-options before deploying.
  DBInstanceClass:
    Description: 'The instance type of database server.'
    Type: String
    Default: 'db.t3.medium'
    AllowedValues: ['db.t3.medium','db.t4g.medium','db.r6g.large','db.r6i.large','db.r7g.large']

  # Master user name created for the cluster
  DBMasterUsername:
    Description: 'The master user name for the DB instance (ignored when DBSnapshotIdentifier is set, value used from snapshot).'
    Type: String
    Default: master

  VPCSecurityGroupCluster:
    Description: 'Security group for the DB cluster instances'
    Type: AWS::EC2::SecurityGroup::Id

  DBMasterUserPassword:
    Description: 'This is the password for the master user'
    Type: String
    Default: masteruserpw
    NoEcho: true


  # Version of the Database engine
  # March 16. 2024 : Added new versions and changed the default to 15.2
  DBEngineVersion:
    Description: Select Database Engine Version
    Type: String
    Default: 17.9
    AllowedValues:
      # Confirmed in the AWS console "Engine version" dropdown (14.x is not offered)
      - 15.10
      - 15.12
      - 15.13
      - 15.14
      - 15.15
      - 15.17
      - 15.18
      - 15.19
      - 15.20
      - 16.8
      - 16.9
      - 16.10
      - 16.11
      - 16.13
      - 16.14
      - 16.15
      - 16.16
      - 17.4
      - 17.5
      - 17.6
      - 17.7
      - 17.9
      - 17.10
      - 17.11
      - 17.12
      - 18.3
      - 18.4
      - 18.6
      - 18.7


# Used as globals
Mappings:
  ClusterSettings:
    global:
      dbSchema: labdb
      dbDriver: pgsql


# Resources for the cluster
Resources:

  # Create Aurora cluster
  # https://docs.aws.amazon.com/AWSCloudFormation/latest/UserGuide/aws-resource-rds-dbcluster.html
  DBCluster:
    Type: AWS::RDS::DBCluster
    Properties:
      DBClusterIdentifier: !Sub ${TemplateName}-cluster
      Engine: aurora-postgresql
      EngineVersion : !Ref DBEngineVersion
      Port: 5432
      DBSubnetGroupName: !Ref DBSubnetGroup
      BackupRetentionPeriod: 7
      MasterUsername: !Ref DBMasterUsername
      MasterUserPassword: !Ref DBMasterUserPassword
      DatabaseName: !FindInMap [ ClusterSettings, global, dbSchema ]
      StorageEncrypted: true
      VpcSecurityGroupIds: [ !Ref VPCSecurityGroupCluster ]
      Tags:
        - Key: Name
          Value: !Sub ${TemplateName}-cluster


  # Deploy the first cluster node (always the writer)
  DBPrimaryNode:
    Type: AWS::RDS::DBInstance
    DependsOn: DBCluster
    Properties:
      DBInstanceIdentifier: !Sub ${TemplateName}-node-01
      DBClusterIdentifier: !Ref DBCluster
      DBInstanceClass: !Ref DBInstanceClass
      Engine: aurora-postgresql
      EngineVersion : !Ref DBEngineVersion
      PubliclyAccessible: false
      Tags:
        - Key: Name
          Value: !Sub ${TemplateName}-node-01


# Outputs
Outputs:
  DBClusterId:
    Description: Cluster resource ARN
    Value: !Ref DBCluster
  clusterEndpoint:
      Description: Aurora Cluster Endpoint
      Value: !GetAtt DBCluster.Endpoint.Address
  readerEndpoint:
    Description: Aurora Reader Endpoint
    Value: !GetAtt DBCluster.ReadEndpoint.Address
  Port:
    Description: Aurora Endpoint Port
    Value: !GetAtt DBCluster.Endpoint.Port
  DatabaseName:
    Description: Database Name
    Value: !FindInMap [ ClusterSettings, global, dbSchema ]
  DBUsername:
    Description: Database master username
    Value: !Ref DBMasterUsername
  PsqlCommand:
    Description: psql command to connect to the cluster endpoint (prompts for the password)
    Value: !Join
      - ''
      - - 'psql -h '
        - !GetAtt DBCluster.Endpoint.Address
        - ' -p '
        - !GetAtt DBCluster.Endpoint.Port
        - ' -U '
        - !Ref DBMasterUsername
        - ' -d '
        - !FindInMap [ ClusterSettings, global, dbSchema ]

```

Using below yml code, create config file `/tmp/aws/cft/setup-aurora-cluster.yml`.
Then create the resources required using aws cli.

```bash
mkdir -p /tmp/aws/cft/
cd /tmp/aws/cft

nano ./setup-aurora-cluster.yml

# Set values for the pre-existing network resources (replace the placeholders)
export AWS_REGION=ap-south-1
export STACK_NAME=rdsa-postgresql-stack

# Fetch default vpc and subnet
export VPC_ID=$(aws ec2 describe-vpcs --filters "Name=tag:Name,Values=my-vpc" --query "Vpcs[].VpcId" --output text)
export DB_SUBNET_GROUP="private-subnets"
export DB_SECURITY_GROUP=$(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$VPC_ID" "Name=group-name,Values=postgres-all" --query "SecurityGroups[].GroupId" --output text)
export DB_PASSWORD=$RDS_PASSWORD

echo "VPC Id: $VPC_ID"
echo "Db subnet group: $DB_SUBNET_GROUP"

# Create the stack (waits until it finishes)
aws cloudformation deploy \
  --region "$AWS_REGION" \
  --stack-name "$STACK_NAME" \
  --template-file ./setup-aurora-cluster.yml \
  --parameter-overrides \
    RdsAuroraVPC="$VPC_ID" \
    DBSubnetGroup="$DB_SUBNET_GROUP" \
    VPCSecurityGroupCluster="$DB_SECURITY_GROUP" \
    DBMasterUserPassword="$DB_PASSWORD"

# Show the outputs (endpoints, port, database name)
aws cloudformation describe-stacks --region "$AWS_REGION" --stack-name "$STACK_NAME" \
  --query "Stacks[0].Outputs" --output table

# Check the cluster and writer instance (Engine should be aurora-postgresql)
aws rds describe-db-clusters --region "$AWS_REGION" --db-cluster-identifier rdsa-postgresql-cluster \
  --query "DBClusters[0].{Status:Status,Engine:Engine,Version:EngineVersion}" --output table
aws rds describe-db-instances --region "$AWS_REGION" --db-instance-identifier rdsa-postgresql-node-01 \
  --query "DBInstances[0].{Status:DBInstanceStatus,Class:DBInstanceClass}" --output table

# Remove everything the stack created (waits until it is gone)
aws cloudformation delete-stack --region "$AWS_REGION" --stack-name "$STACK_NAME"
aws cloudformation wait stack-delete-complete --region "$AWS_REGION" --stack-name "$STACK_NAME"

```

Notes:
- The stack does not take a snapshot when it is deleted, so data in the cluster is lost. Take a manual snapshot first if you need the data.
- The password is passed on the command line, so it can show up in shell history. The `read -rsp` line keeps it out of your history; avoid typing it inline.

## Terraform

Equivalent to the CloudFormation template above: one Aurora PostgreSQL cluster and one writer instance, using the existing VPC subnet group and security group. The `RdsAuroraVPC` parameter is not needed here because the subnet group already sets the VPC.

Create these files in a new folder, for example `/tmp/aws/tf/`.

Run it:

```bash
# base directory
cd aws-rds-aurora/basics/sec4--setup-aurora-db-instance

# Password stays out of files and shell history
read -rsp "Master password: " TF_VAR_db_master_password; echo
export TF_VAR_db_master_password

# Replace the placeholders with your existing subnet group and security group
cat > terraform.tfvars <<'EOF'
db_subnet_group            = "my-rds-subnet-group"
vpc_security_group_cluster = "sg-xxxxxxxx"
EOF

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

Notes:
- `skip_final_snapshot = true` matches the CloudFormation template, so deleting the cluster drops its data. Set it to `false` and add `final_snapshot_identifier` if you need a snapshot on destroy.
- Terraform state (`terraform.tfstate`) holds the master password in plain text. Keep it out of git.




