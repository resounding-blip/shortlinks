resource "aws_vpc" "main" {
  cidr_block = "10.0.0.0/16"
  # Without both, the cluster's nodes can't register with it
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "link-shortener" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
}

# One subnet in each zone, because EKS asks for two zones
resource "aws_subnet" "public" {
  for_each = {
    "eu-central-1a" = "10.0.0.0/24"
    "eu-central-1b" = "10.0.1.0/24"
  }
  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = each.value
  # The nodes reach EKS over the internet, so each needs a public address
  map_public_ip_on_launch = true
}

# This route is what makes the subnets public
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
}

resource "aws_route_table_association" "public" {
  for_each       = aws_subnet.public
  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}
