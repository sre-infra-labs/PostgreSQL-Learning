data "aws_vpc" "selected" {
  tags = {
    Name = var.vpc
  }

  # filter {
  #   name = "tag:Name"
  #   values = [var.vpc]
  # }
}




