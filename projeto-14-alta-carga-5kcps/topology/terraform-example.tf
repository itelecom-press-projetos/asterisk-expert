###############################################################################
# terraform-example.tf
# Topologia AWS para o Projeto 14 — Alta Carga (5k CPS).
#
# 3 nós:
#   - asterisk-sip   : c6i.xlarge   (4 vCPU,  8 GB) — signaling
#   - rtpengine      : c6i.2xlarge  (8 vCPU, 16 GB) — media
#   - asterisk-app   : c6i.large    (2 vCPU,  4 GB) — business logic
#
# Ajuste region, AMI, subnets e key_name antes de aplicar.
###############################################################################

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
}

provider "aws" {
  region = "us-east-1"
}

variable "ami_id"     { default = "ami-0c7217cdde317cfec" } # Ubuntu 22.04
variable "key_name"   { default = "telecom-prod" }
variable "subnet_id"  { default = "subnet-abc123" }
variable "vpc_id"     { default = "vpc-abc123" }

# --- Security Group: signaling ---
resource "aws_security_group" "sip" {
  name        = "asterisk-sip"
  vpc_id      = var.vpc_id
  description = "Signaling node — SIP/UDP 5060"

  ingress {
    from_port   = 5060
    to_port     = 5060
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port = 0; to_port = 0; protocol = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# --- Security Group: rtpengine ---
resource "aws_security_group" "rtp" {
  name        = "rtpengine-media"
  vpc_id      = var.vpc_id
  description = "Media node — RTP 30000-60000 + ng-protocol 2223 interno"

  ingress {
    from_port   = 30000
    to_port     = 60000
    protocol    = "udp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port       = 2223
    to_port         = 2223
    protocol        = "udp"
    security_groups = [aws_security_group.sip.id]
  }
  egress {
    from_port = 0; to_port = 0; protocol = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# --- Nó 1: asterisk-sip (signaling) ---
resource "aws_instance" "asterisk_sip" {
  ami                    = var.ami_id
  instance_type          = "c6i.xlarge"        # 4 vCPU, 8 GB
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.sip.id]
  key_name               = var.key_name

  # Enhanced networking (SR-IOV)
  ena_support = true

  root_block_device {
    volume_type = "gp3"
    volume_size = 50
    iops        = 3000
  }

  tags = { Name = "asterisk-sip", Role = "signaling" }
}

# --- Nó 2: rtpengine (media) ---
resource "aws_instance" "rtpengine" {
  ami                    = var.ami_id
  instance_type          = "c6i.2xlarge"       # 8 vCPU, 16 GB, até 12,5G NIC
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.rtp.id]
  key_name               = var.key_name

  ena_support = true

  root_block_device {
    volume_type = "gp3"
    volume_size = 50
  }

  tags = { Name = "rtpengine", Role = "media" }
}

# --- Nó 3: asterisk-app (business logic) ---
resource "aws_instance" "asterisk_app" {
  ami                    = var.ami_id
  instance_type          = "c6i.large"         # 2 vCPU, 4 GB
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.sip.id]
  key_name               = var.key_name

  root_block_device {
    volume_type = "gp3"
    volume_size = 30
  }

  tags = { Name = "asterisk-app", Role = "app" }
}

output "sip_public_ip"  { value = aws_instance.asterisk_sip.public_ip }
output "rtp_public_ip"  { value = aws_instance.rtpengine.public_ip }
output "app_private_ip" { value = aws_instance.asterisk_app.private_ip }
