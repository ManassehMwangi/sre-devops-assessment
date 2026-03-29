# ─── Data: latest Ubuntu 22.04 LTS AMI ────────────────────────────────────────
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ─── VPC ──────────────────────────────────────────────────────────────────────
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "vpc-sre-assessment" }
}

# ─── Internet Gateway (needed for public subnet outbound) ─────────────────────
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "igw-sre-assessment" }
}

# ─── Subnets ──────────────────────────────────────────────────────────────────
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidr
  map_public_ip_on_launch = false # we assign an EIP explicitly to instance 1

  tags = { Name = "subnet-public-sre" }
}

resource "aws_subnet" "private" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.private_subnet_cidr
  map_public_ip_on_launch = false # instance 2 gets no public IP

  tags = { Name = "subnet-private-sre" }
}

# ─── Route tables ─────────────────────────────────────────────────────────────
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = { Name = "rt-public-sre" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Private subnet has no default route to the internet (no NAT gateway)
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "rt-private-sre" }
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

# ─── Security Group: Instance 1 (gateway / public) ────────────────────────────
resource "aws_security_group" "instance1" {
  name        = "sre-instance1-gateway"
  description = "Gateway VM - SSH from my IP, HTTP/HTTPS from anywhere"
  vpc_id      = aws_vpc.main.id

  # SSH from your IP only
  ingress {
    description = "SSH from operator IP"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ssh_cidr]
  }

  # HTTP from anywhere
  ingress {
    description = "HTTP from anywhere"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # HTTPS from anywhere
  ingress {
    description = "HTTPS from anywhere"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # All outbound allowed
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "sre-instance1-gateway" }
}

# ─── Security Group: Instance 2 (app server / private) ────────────────────────
resource "aws_security_group" "instance2" {
  name        = "sre-instance2-appserver"
  description = "App server - all traffic from public subnet only, deny everything else"
  vpc_id      = aws_vpc.main.id

  # All traffic from the public subnet (instance 1 → instance 2)
  ingress {
    description = "All traffic from public subnet"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.public_subnet_cidr]
  }

  # All outbound allowed (so instance 2 can respond and reach instance 1)
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "sre-instance2-appserver" }
}

# ─── EC2 Instance 1: Gateway (public) ─────────────────────────────────────────
resource "aws_instance" "instance1" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.instance1.id]
  key_name               = var.key_pair_name

  tags = { Name = "instance1-gateway" }
}

# Elastic IP for instance 1 — static public IP
resource "aws_eip" "instance1" {
  instance = aws_instance.instance1.id
  domain   = "vpc"

  tags = { Name = "eip-instance1-gateway" }

  depends_on = [aws_internet_gateway.main]
}

# ─── EC2 Instance 2: App Server (private, no public IP) ───────────────────────
resource "aws_instance" "instance2" {
  ami                    = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.instance2.id]
  key_name               = var.key_pair_name
  # No EIP — intentionally internal only

  tags = { Name = "instance2-appserver" }
}
