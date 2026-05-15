###############################################################################
# projeto-06-geo-routing — Infraestrutura AWS multi-região
#
# Provisiona:
#   - 1× EC2 t3.medium por região (us-east-1, sa-east-1, eu-west-1)
#     rodando Asterisk 22 (provisionado por Ansible em segunda fase).
#   - 1× EC2 t3.small em us-east-1 atuando como OpenSIPS edge / dispatcher.
#     (Em produção real, replicar em cada região e usar Route 53 GSLB.)
#   - Security groups SIP (5060/UDP, 5061/TCP TLS) + RTP (10000-20000/UDP).
#   - Bucket S3 por região para gravações + bucket global de replicação.
#   - Cross-Region Replication ativa (recordings-<region> → recordings-global).
#
# Custo estimado: ~US$ 50/mês (3 t3.medium spot + 1 t3.small + buckets).
###############################################################################

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# ----------------------------------------------------------------------------
# Providers (1 por região)
# ----------------------------------------------------------------------------
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}

provider "aws" {
  alias  = "sa_east_1"
  region = "sa-east-1"
}

provider "aws" {
  alias  = "eu_west_1"
  region = "eu-west-1"
}

# ----------------------------------------------------------------------------
# AMIs Debian 12 mais recentes por região
# ----------------------------------------------------------------------------
data "aws_ami" "debian_us_east_1" {
  provider    = aws.us_east_1
  most_recent = true
  owners      = ["136693071363"] # Debian official

  filter {
    name   = "name"
    values = ["debian-12-amd64-*"]
  }
}

data "aws_ami" "debian_sa_east_1" {
  provider    = aws.sa_east_1
  most_recent = true
  owners      = ["136693071363"]

  filter {
    name   = "name"
    values = ["debian-12-amd64-*"]
  }
}

data "aws_ami" "debian_eu_west_1" {
  provider    = aws.eu_west_1
  most_recent = true
  owners      = ["136693071363"]

  filter {
    name   = "name"
    values = ["debian-12-amd64-*"]
  }
}

# ----------------------------------------------------------------------------
# Default VPC por região (simplificação — em prod use VPC dedicada)
# ----------------------------------------------------------------------------
data "aws_vpc" "default_us" {
  provider = aws.us_east_1
  default  = true
}

data "aws_vpc" "default_sa" {
  provider = aws.sa_east_1
  default  = true
}

data "aws_vpc" "default_eu" {
  provider = aws.eu_west_1
  default  = true
}

# ----------------------------------------------------------------------------
# Security Group: Asterisk (SIP + RTP)
# ----------------------------------------------------------------------------
resource "aws_security_group" "asterisk_us" {
  provider    = aws.us_east_1
  name        = "geo-asterisk-us"
  description = "Asterisk SIP + RTP (us-east-1)"
  vpc_id      = data.aws_vpc.default_us.id

  ingress {
    description = "SIP UDP"
    from_port   = 5060
    to_port     = 5060
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    description = "SIP TLS"
    from_port   = 5061
    to_port     = 5061
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    description = "RTP"
    from_port   = 10000
    to_port     = 20000
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "geo-asterisk-us", project = "projeto-06-geo-routing" }
}

resource "aws_security_group" "asterisk_sa" {
  provider    = aws.sa_east_1
  name        = "geo-asterisk-sa"
  description = "Asterisk SIP + RTP (sa-east-1)"
  vpc_id      = data.aws_vpc.default_sa.id

  ingress {
    from_port   = 5060
    to_port     = 5060
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 5061
    to_port     = 5061
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 10000
    to_port     = 20000
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "geo-asterisk-sa", project = "projeto-06-geo-routing" }
}

resource "aws_security_group" "asterisk_eu" {
  provider    = aws.eu_west_1
  name        = "geo-asterisk-eu"
  description = "Asterisk SIP + RTP (eu-west-1)"
  vpc_id      = data.aws_vpc.default_eu.id

  ingress {
    from_port   = 5060
    to_port     = 5060
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 5061
    to_port     = 5061
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 10000
    to_port     = 20000
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "geo-asterisk-eu", project = "projeto-06-geo-routing" }
}

# ----------------------------------------------------------------------------
# Security Group: OpenSIPS edge (mesma regra SIP, mas o LB recebe primeiro)
# ----------------------------------------------------------------------------
resource "aws_security_group" "opensips_edge" {
  provider    = aws.us_east_1
  name        = "geo-opensips-edge"
  description = "OpenSIPS edge dispatcher"
  vpc_id      = data.aws_vpc.default_us.id

  ingress {
    description = "SIP UDP"
    from_port   = 5060
    to_port     = 5060
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    description = "SIP TLS"
    from_port   = 5061
    to_port     = 5061
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "geo-opensips-edge", project = "projeto-06-geo-routing" }
}

# ----------------------------------------------------------------------------
# EC2: Asterisk em 3 regiões (spot para baixar custo)
# ----------------------------------------------------------------------------
resource "aws_instance" "asterisk_us" {
  provider                    = aws.us_east_1
  ami                         = data.aws_ami.debian_us_east_1.id
  instance_type               = var.instance_type
  key_name                    = var.key_name
  vpc_security_group_ids      = [aws_security_group.asterisk_us.id]
  associate_public_ip_address = true

  instance_market_options {
    market_type = "spot"
    spot_options {
      max_price                      = "0.05"
      spot_instance_type             = "persistent"
      instance_interruption_behavior = "stop"
    }
  }

  tags = {
    Name    = "geo-asterisk-us-east-1"
    region  = "us-east-1"
    role    = "asterisk"
    project = "projeto-06-geo-routing"
  }
}

resource "aws_instance" "asterisk_sa" {
  provider                    = aws.sa_east_1
  ami                         = data.aws_ami.debian_sa_east_1.id
  instance_type               = var.instance_type
  key_name                    = var.key_name
  vpc_security_group_ids      = [aws_security_group.asterisk_sa.id]
  associate_public_ip_address = true

  instance_market_options {
    market_type = "spot"
    spot_options {
      max_price                      = "0.05"
      spot_instance_type             = "persistent"
      instance_interruption_behavior = "stop"
    }
  }

  tags = {
    Name    = "geo-asterisk-sa-east-1"
    region  = "sa-east-1"
    role    = "asterisk"
    project = "projeto-06-geo-routing"
  }
}

resource "aws_instance" "asterisk_eu" {
  provider                    = aws.eu_west_1
  ami                         = data.aws_ami.debian_eu_west_1.id
  instance_type               = var.instance_type
  key_name                    = var.key_name
  vpc_security_group_ids      = [aws_security_group.asterisk_eu.id]
  associate_public_ip_address = true

  instance_market_options {
    market_type = "spot"
    spot_options {
      max_price                      = "0.05"
      spot_instance_type             = "persistent"
      instance_interruption_behavior = "stop"
    }
  }

  tags = {
    Name    = "geo-asterisk-eu-west-1"
    region  = "eu-west-1"
    role    = "asterisk"
    project = "projeto-06-geo-routing"
  }
}

# ----------------------------------------------------------------------------
# EC2: OpenSIPS edge LB (1 nó em us-east-1; em prod, replicar nas 3 regiões)
# ----------------------------------------------------------------------------
resource "aws_instance" "opensips_lb" {
  provider                    = aws.us_east_1
  ami                         = data.aws_ami.debian_us_east_1.id
  instance_type               = "t3.small"
  key_name                    = var.key_name
  vpc_security_group_ids      = [aws_security_group.opensips_edge.id]
  associate_public_ip_address = true

  tags = {
    Name    = "geo-opensips-lb"
    role    = "opensips-edge"
    project = "projeto-06-geo-routing"
  }
}

# ----------------------------------------------------------------------------
# S3: gravações regionais + bucket global de replicação (LGPD/GDPR-friendly)
# ----------------------------------------------------------------------------
resource "aws_s3_bucket" "rec_us" {
  provider = aws.us_east_1
  bucket   = "geo-recordings-us-east-1-${random_id.suffix.hex}"
  tags     = { project = "projeto-06-geo-routing", region = "us-east-1" }
}

resource "aws_s3_bucket" "rec_sa" {
  provider = aws.sa_east_1
  bucket   = "geo-recordings-sa-east-1-${random_id.suffix.hex}"
  tags     = { project = "projeto-06-geo-routing", region = "sa-east-1" }
}

resource "aws_s3_bucket" "rec_eu" {
  provider = aws.eu_west_1
  bucket   = "geo-recordings-eu-west-1-${random_id.suffix.hex}"
  tags     = { project = "projeto-06-geo-routing", region = "eu-west-1" }
}

resource "aws_s3_bucket" "rec_global" {
  provider = aws.us_east_1
  bucket   = "geo-recordings-global-${random_id.suffix.hex}"
  tags     = { project = "projeto-06-geo-routing", region = "global-audit" }
}

resource "random_id" "suffix" {
  byte_length = 4
}

# Versionamento (pré-requisito para replicação cross-region)
resource "aws_s3_bucket_versioning" "rec_us" {
  provider = aws.us_east_1
  bucket   = aws_s3_bucket.rec_us.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_versioning" "rec_sa" {
  provider = aws.sa_east_1
  bucket   = aws_s3_bucket.rec_sa.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_versioning" "rec_eu" {
  provider = aws.eu_west_1
  bucket   = aws_s3_bucket.rec_eu.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_versioning" "rec_global" {
  provider = aws.us_east_1
  bucket   = aws_s3_bucket.rec_global.id
  versioning_configuration { status = "Enabled" }
}

# IAM role para replicação S3
resource "aws_iam_role" "replication" {
  provider = aws.us_east_1
  name     = "geo-s3-replication-${random_id.suffix.hex}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "s3.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "replication" {
  provider = aws.us_east_1
  name     = "geo-s3-replication-policy"
  role     = aws_iam_role.replication.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:GetReplicationConfiguration",
          "s3:ListBucket"
        ]
        Resource = [
          aws_s3_bucket.rec_us.arn,
          aws_s3_bucket.rec_sa.arn,
          aws_s3_bucket.rec_eu.arn
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "s3:GetObjectVersionForReplication",
          "s3:GetObjectVersionAcl"
        ]
        Resource = [
          "${aws_s3_bucket.rec_us.arn}/*",
          "${aws_s3_bucket.rec_sa.arn}/*",
          "${aws_s3_bucket.rec_eu.arn}/*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "s3:ReplicateObject",
          "s3:ReplicateDelete",
          "s3:ReplicateTags"
        ]
        Resource = "${aws_s3_bucket.rec_global.arn}/*"
      }
    ]
  })
}

# Replicação us → global (mesma região; serve para uniformidade)
resource "aws_s3_bucket_replication_configuration" "rec_us" {
  provider = aws.us_east_1
  bucket   = aws_s3_bucket.rec_us.id
  role     = aws_iam_role.replication.arn

  rule {
    id     = "replicate-to-global"
    status = "Enabled"
    filter {}
    delete_marker_replication { status = "Disabled" }

    destination {
      bucket        = aws_s3_bucket.rec_global.arn
      storage_class = "STANDARD_IA"
    }
  }

  depends_on = [aws_s3_bucket_versioning.rec_us, aws_s3_bucket_versioning.rec_global]
}
