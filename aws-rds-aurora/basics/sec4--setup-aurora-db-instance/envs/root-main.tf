data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  account_id          = data.aws_caller_identity.current.account_id
  is_emulator_active  = local.account_id == "000000000000" ? true : false
  ssh_key_filename    = "${local.is_emulator_active?"floci":"aws"}-${var.ssh_key_name}.pem"
  ssh_user            = local.is_emulator_active ? "root" : "ec2-user"

  # floci only: Docker DNS name of the floci-aws container. Resolves on floci_default, and unlike
  # an IP it stays valid when floci restarts and Docker reassigns container addresses.
  floci_endpoint_host = "floci-aws"

  # floci only: point the AWS CLI on the instance at the floci gateway in the VPC.
  # Without this, the CLI sends floci's fake credentials to real AWS and fails with InvalidClientTokenId.
  floci_user_data = <<-EOT
    # floci only: send AWS CLI calls to the floci gateway instead of real AWS
    # Login shells (su -, ssh) do not inherit the container env, so the region and the IMDS endpoint
    # used for the instance profile must be set here too.
    cat > /etc/profile.d/floci.sh <<'FLOCI_ENV'
    export AWS_ENDPOINT_URL=http://${local.floci_endpoint_host}:4566
    export AWS_DEFAULT_REGION=ap-south-1
    export AWS_EC2_METADATA_SERVICE_ENDPOINT=http://${local.floci_endpoint_host}:9169
    FLOCI_ENV
    chmod 644 /etc/profile.d/floci.sh
  EOT
}



