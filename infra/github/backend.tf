# State is a local file for now: terraform.tfstate in this folder. It is not committed
# (the .gitignore of the repository lists *.tfstate*), so back it up before you delete
# the folder; if it is lost, `tofu import` brings the resources back (see README.md).
# It holds no secret: this root manages none.
#
# To move it to S3 later, like the devops-portfolio root, replace this block with
#
#   backend "s3" {
#     bucket       = "portfolio-tfstate-x7k2m9qd4t"
#     key          = "socker/github/terraform.tfstate"
#     region       = "us-east-1"
#     encrypt      = true
#     use_lockfile = true
#   }
#
# and run `tofu init -migrate-state` after `aws login --profile portfolio-bootstrap`.
# (Whether the IAM policy of that bucket allows the new key is not known.)
terraform {
  backend "local" {
    path = "terraform.tfstate"
  }
}
