terraform {
  required_version = "~> 1.17"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
  # Settings come from backend.hcl at init: it names account IDs, never committed
  backend "s3" {}
}

# No profile: CI signs in its own way. Every resource gets the tag, to find it
provider "aws" {
  region = "eu-central-1"
  default_tags {
    tags = { Project = "link-shortener" }
  }
}
