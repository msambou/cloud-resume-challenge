# GitHub Actions → AWS via OIDC (replaces long-lived access keys).
#
# Standalone root module: it only creates IAM resources and never touches the
# site bucket, so it is safe to apply on its own:
#
#   cd iac/github-oidc && terraform init && terraform apply
#
# Creates:
#   - the GitHub OIDC identity provider (skip by setting github_oidc_provider_arn
#     if your account already has one for token.actions.githubusercontent.com)
#   - a deploy role that only the "production" environment of this repo can assume
#   - a least-privilege policy: sync to the site bucket, optionally invalidate CloudFront

terraform {
  required_version = ">= 1.3"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 4.27"
    }
  }
}

provider "aws" {
  region = "us-east-2"
}

variable "bucket_name" {
  description = "Name of the S3 bucket the site is deployed to"
  type        = string
  default     = "mikesambou.com"
}

variable "github_repository" {
  description = "owner/name of the GitHub repository allowed to deploy"
  type        = string
  default     = "msambou/cloud-resume-challenge"
}

variable "github_environment" {
  description = "GitHub Actions environment the deploy job runs in"
  type        = string
  default     = "production"
}

variable "github_oidc_provider_arn" {
  description = "ARN of an existing GitHub OIDC provider; leave empty to create one"
  type        = string
  default     = ""
}

variable "cloudfront_distribution_arn" {
  description = "Optional CloudFront distribution ARN the deploy role may invalidate"
  type        = string
  default     = ""
}

resource "aws_iam_openid_connect_provider" "github" {
  count = var.github_oidc_provider_arn == "" ? 1 : 0

  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  # AWS validates GitHub's certificate against its own trust store; these
  # values are only required by the provider schema.
  thumbprint_list = [
    "6938fd4d98bab03faadb97b34396831e3780aea1",
    "1c58a3a8518e8759bf075b76b750d4f2df264fcd",
  ]
}

locals {
  bucket_arn = "arn:aws:s3:::${var.bucket_name}"

  github_oidc_provider_arn = (
    var.github_oidc_provider_arn != ""
    ? var.github_oidc_provider_arn
    : aws_iam_openid_connect_provider.github[0].arn
  )
}

data "aws_iam_policy_document" "deploy_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Only jobs running in this repo's production environment.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repository}:environment:${var.github_environment}"]
    }
  }
}

resource "aws_iam_role" "deploy" {
  name                 = "github-deploy-mikesambou-site"
  description          = "Assumed by GitHub Actions to deploy mikesambou.com"
  assume_role_policy   = data.aws_iam_policy_document.deploy_trust.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "deploy" {
  statement {
    sid       = "ListBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
  }

  statement {
    sid       = "WriteObjects"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.bucket_arn}/*"]
  }

  dynamic "statement" {
    for_each = var.cloudfront_distribution_arn == "" ? [] : [var.cloudfront_distribution_arn]
    content {
      sid       = "InvalidateCache"
      actions   = ["cloudfront:CreateInvalidation"]
      resources = [statement.value]
    }
  }
}

resource "aws_iam_role_policy" "deploy" {
  name   = "deploy-site"
  role   = aws_iam_role.deploy.id
  policy = data.aws_iam_policy_document.deploy.json
}

output "deploy_role_arn" {
  description = "Set this as the AWS_DEPLOY_ROLE_ARN secret in GitHub"
  value       = aws_iam_role.deploy.arn
}
