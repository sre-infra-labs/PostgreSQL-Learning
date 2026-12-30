# Setup Bastion Host to access aurora postgres

Refer: `cluster-basic/bastion-host.yml`

## Test setup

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

## Setup Tasks

1. Setup the bastion host using Terraform/CFT
2. Configure EC2 instance using ansible playbook
   - install tools
   - configure environment variables in ~/.custom_vars
   - setup ~/.pgpass file
4. Test the setup by connecting to the cluster

## Cloudformation

```yaml
---
## 
## Creates an EC2 host to interact with DB cluster
##
## Changelog:
##
## Dependencies:
## none
##
## This sample code is made available under the MIT-0 license. See the LICENSE file.

AWSTemplateFormatVersion: 2010-09-09
Description: Host for interacting with the DB cluster
## Parameters
Parameters:
  TemplateName:
    Type: String
    Default: rdsa-bastion-host
    Description: Name used for different elements created.
  KeyName:
    Description: Amazon EC2 KeyPair
    Default: 'ssh-key'
    # Type: AWS::EC2::KeyPair::KeyName
    Type: String
  BastionHostInstanceName:
    Description: Name of the Bastion Host Instance
    Default: 'rdsa-bastion-host'
    Type: String
  VpcId:
    Description: Enter the VPC ID
    Type: AWS::EC2::VPC::Id
  PublicSubnetIds:
    Description: Enter the Public Subnets
    Type: AWS::EC2::Subnet::Id
  InstanceType:
    Description: Instance family for the test instance
    Default: t3.medium
    Type: String
    AllowedValues: 
      - "t2.micro"
      - "t2.small"
      - "t3.micro"
      - "t3.small"
      - "t3.medium"
  # https://aws.amazon.com/blogs/compute/query-for-the-latest-amazon-linux-ami-ids-using-aws-systems-manager-parameter-store/
  LatestAmiId:
    Type: 'AWS::SSM::Parameter::Value<AWS::EC2::Image::Id>'
    Default: 'ami-0593d733c2fc5bd2e'

# Conditions
Conditions:
  HasNoKeyName: !Equals [!Ref KeyName, '']

# Resources
Resources:

  # Bastion Host Security Group
  HostSecurityGroup:
    Type: AWS::EC2::SecurityGroup
    Properties:
      GroupDescription: Open Port 22 for ssh
      VpcId: !Ref VpcId
      SecurityGroupIngress:
        - IpProtocol: tcp
          FromPort: "22"    # SSH
          ToPort: "22"
          CidrIp: 0.0.0.0/0
        - IpProtocol: tcp
          FromPort: "8080"  # Used for PgAdmin
          ToPort: "8080"
          CidrIp: 0.0.0.0/0
        - IpProtocol: tcp
          FromPort: "3306"  # Allow connection to local mysql from DMS
          ToPort: "3306"
          CidrIp: 10.0.0.0/16
        - IpProtocol: tcp
          FromPort: "3389"  # Windows RDP
          ToPort: "3389"
          CidrIp: 0.0.0.0/0
        - IpProtocol: tcp
          FromPort: "8082"  # Future use
          ToPort: "8082"
          CidrIp: 0.0.0.0/0


  # Bastion host role
  BastionHostRole:
    Type: AWS::IAM::Role
    Properties:
      RoleName: !Sub ${TemplateName}-bastion-${AWS::Region}
      AssumeRolePolicyDocument:
        Version: 2012-10-17
        Statement:
          - Effect: Allow
            Action:
              - sts:AssumeRole
            Principal:
              Service:
                - ec2.amazonaws.com
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/AdministratorAccess


  # Bastion host profile
  BastionHostInstanceProfile: 
    Type: "AWS::IAM::InstanceProfile"
    DependsOn: BastionHostRole
    Properties: 
      Path: "/"
      Roles: 
        - !Ref BastionHostRole

  # Bastion host EC2 instance
  BastionEC2Instance:
    Type: AWS::EC2::Instance
    DependsOn: [BastionHostInstanceProfile, HostSecurityGroup, BastionHostRole]
    Properties:
      InstanceType: !Ref InstanceType
      # ImageId:
        # Fn::FindInMap:
        #   - RegionMap
        #   - !Ref AWS::Region
        #   - AMI
      ImageId: !Ref LatestAmiId
      SecurityGroupIds:
        - !Ref HostSecurityGroup
      SubnetId: !Ref PublicSubnetIds
      IamInstanceProfile: !Ref BastionHostInstanceProfile
      Tags:
        - Key: Name
          #Value: "RDSA Bastion Host Instance"
          Value: !Ref BastionHostInstanceName
      # KeyName: !Ref KeyName
      KeyName: !If [HasNoKeyName,  !Ref AWS::NoValue , !Ref KeyName]

Outputs:
  BastionHostIP:
    Description: The Public Ip
    Value: !GetAtt BastionEC2Instance.PublicIp
  ConnectionCMD:
    Value:
      !Join [
        "",
        [
          ssh -A -J ec2-user@,
          !GetAtt BastionEC2Instance.PublicIp
        ],
      ]
    Description: Copy and run it in your shell
```

## Terraform

The terraform config creates aurora postgres db cluster along with bastion host required for this section 4 setup.

Create these files in a new folder, for example `/tmp/aws/tf/`.

Run it:

```bash
# base directory
cd aws-rds-aurora/basics/sec4--setup-aurora-db-instance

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

## Ansible Playbook

```bash
cd /stale-storage/GitHub/PostgreSQL-Learning/aws-rds-aurora/basics/sec4--setup-aurora-db-instance

# run playbook
ansible-playbook playbook-configure-bastion-host.yml
```




