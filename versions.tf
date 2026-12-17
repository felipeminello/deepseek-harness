terraform {
  required_version = ">= 1.17"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  # POC: o state fica local (terraform.tfstate, ignorado pelo git).
  # Para compartilhar o state, troque por um backend S3 com lock nativo:
  #
  # backend "s3" {
  #   bucket       = "<bucket-de-state>"
  #   key          = "deepseek-harness/terraform.tfstate"
  #   region       = "us-east-1"
  #   use_lockfile = true
  # }
}
