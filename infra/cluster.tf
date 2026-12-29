# Names the cluster, both roles, the VPC and the Project tag. An account allows
# each cluster and role name once, so a second copy needs another name
variable "name" {
  type    = string
  default = "link-shortener"
}

# What EKS itself may do in the account
resource "aws_iam_role" "cluster" {
  name = "${var.name}-cluster"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "eks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "cluster" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# What each node may do: join the cluster, give pods addresses, pull images
resource "aws_iam_role" "nodes" {
  name = "${var.name}-nodes"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "nodes" {
  for_each = toset([
    "AmazonEKSWorkerNodePolicy",
    "AmazonEKS_CNI_Policy",
    "AmazonEC2ContainerRegistryPullOnly",
  ])
  role       = aws_iam_role.nodes.name
  policy_arn = "arn:aws:iam::aws:policy/${each.key}"
}

resource "aws_eks_cluster" "main" {
  name     = var.name
  role_arn = aws_iam_role.cluster.arn
  version  = "1.37"
  # Without this, an old version moves to extended support, at six times the price
  upgrade_policy {
    support_type = "STANDARD"
  }
  vpc_config {
    subnet_ids = [for subnet in aws_subnet.public : subnet.id]
  }
  # EKS needs the policy before it makes the cluster, and until it is deleted
  depends_on = [aws_iam_role_policy_attachment.cluster]
}

# Two machines across the two zones; the group replaces one that is lost
resource "aws_eks_node_group" "main" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "nodes"
  node_role_arn   = aws_iam_role.nodes.arn
  subnet_ids      = [for subnet in aws_subnet.public : subnet.id]
  capacity_type   = "ON_DEMAND"
  instance_types  = ["t3.small"]
  scaling_config {
    min_size     = 2
    desired_size = 2
    max_size     = 2
  }
  # A node joins only with its policies and a route to the internet, and
  # destroy keeps both until the nodes are gone
  depends_on = [
    aws_iam_role_policy_attachment.nodes,
    aws_route_table_association.public,
  ]
}
