# The repository itself. It is created by this root (no import needed), empty, and
# the local history is pushed to it afterwards.
# Destroying this root must never delete the repository.

resource "github_repository" "this" {
  name        = var.repository_name
  description = var.repository_description
  visibility  = var.visibility
  topics      = var.topics

  has_issues   = true # the fallback for reporting a problem, see SECURITY.md
  has_wiki     = false
  has_projects = false

  # Rebase and merge only: it keeps the commit history as written.
  allow_rebase_merge = true
  allow_squash_merge = false
  allow_merge_commit = false
  allow_auto_merge   = false

  delete_branch_on_merge = true

  # Free on public repositories (a paid feature on private ones). Push protection
  # blocks a push that contains a secret. GitHub rejects these settings in the same
  # update that makes a private repository public, so the go-public flip takes two
  # applies (see README.md).
  dynamic "security_and_analysis" {
    for_each = var.enable_secret_scanning ? [1] : []

    content {
      secret_scanning {
        status = "enabled"
      }
      secret_scanning_push_protection {
        status = "enabled"
      }
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

# Dependabot alerts.
resource "github_repository_vulnerability_alerts" "this" {
  repository = github_repository.this.name
  enabled    = true
}
