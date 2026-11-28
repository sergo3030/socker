# State lives in the bucket that the devops-portfolio bootstrap root created, under
# a key of its own. Login: `aws login --profile portfolio-bootstrap`.
terraform {
  backend "s3" {
    bucket       = "portfolio-tfstate-x7k2m9qd4t"
    key          = "socker/github/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
