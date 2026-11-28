# Protection for the default branch, as a ruleset. Pull requests are the only way
# to change `main`, and the CI check must pass first.
#
# It is off while the repository is private (var.manage_ruleset): rulesets on a
# private repository need a paid GitHub plan. It is created when the repository
# goes public.
#
# There are no bypass actors: the rules apply to the owner too. Break-glass if a
# broken required check blocks every merge, from the owner's laptop:
#   tofu apply -var manage_ruleset=true -var ruleset_enforcement=disabled
# fix the check, then apply again without the second variable.

resource "github_repository_ruleset" "main" {
  count = var.manage_ruleset ? 1 : 0

  name        = "protect-main"
  repository  = github_repository.this.name
  target      = "branch"
  enforcement = var.ruleset_enforcement

  conditions {
    ref_name {
      include = ["~DEFAULT_BRANCH"]
      exclude = []
    }
  }

  rules {
    deletion                = true
    non_fast_forward        = true
    required_linear_history = true

    pull_request {
      # One maintainer, so no approval is required. The check is the gate.
      required_approving_review_count   = 0
      dismiss_stale_reviews_on_push     = true
      require_code_owner_review         = false
      require_last_push_approval        = false
      required_review_thread_resolution = false
      allowed_merge_methods             = ["rebase"]
    }

    required_status_checks {
      strict_required_status_checks_policy = false

      dynamic "required_check" {
        for_each = var.required_checks

        content {
          context = required_check.value
        }
      }
    }
  }
}
