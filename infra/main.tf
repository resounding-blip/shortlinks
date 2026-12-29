# The newest Amazon Linux 2023 image for ARM, read in the plan as an ID
# Names one kernel: each release has an image per kernel, made at the same second
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]
  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-6.18-arm64"]
  }
}

resource "aws_security_group" "app" {
  name = "link-shortener"
  # AWS refuses an apostrophe here, and only apply finds out
  description = "The app port from my address; out to anywhere"
  ingress {
    from_port   = 8000
    to_port     = 8000
    protocol    = "tcp"
    cidr_blocks = [var.my_ip]
  }
  # Terraform removes AWS's own outbound rule; dnf, curl and git need this one
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_instance" "app" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = "t4g.small"
  vpc_security_group_ids = [aws_security_group.app.id]
  user_data = templatefile("${path.module}/user-data.sh", {
    repo_url = var.repo_url
    git_ref  = var.git_ref
  })
  # A new git_ref makes a new instance, so the new commit really runs
  user_data_replace_on_change = true
  tags                        = { Name = "link-shortener" }
}

output "app_url" {
  value = "http://${aws_instance.app.public_ip}:8000"
}
