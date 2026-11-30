# Runs with a mocked GitHub provider: no token, no network.

mock_provider "github" {}

# ---------------------------------------------------------------- repository

run "repository_is_public_by_default" {
  command = plan

  assert {
    condition     = github_repository.this.visibility == "public"
    error_message = "visibility must default to public"
  }

  assert {
    condition     = github_repository.this.name == "socker"
    error_message = "the repository is called socker"
  }
}

run "visibility_can_be_set_private" {
  command = plan

  variables {
    visibility = "private"
  }

  assert {
    condition     = github_repository.this.visibility == "private"
    error_message = "the visibility variable must reach the repository"
  }
}

run "bad_visibility_is_rejected" {
  command = plan

  variables {
    visibility = "internal"
  }

  expect_failures = [var.visibility]
}

run "only_rebase_merge_is_allowed" {
  command = plan

  assert {
    condition     = github_repository.this.allow_rebase_merge == true
    error_message = "rebase merge must be allowed"
  }

  assert {
    condition     = github_repository.this.allow_squash_merge == false && github_repository.this.allow_merge_commit == false
    error_message = "squash and merge commits must stay off"
  }

  assert {
    condition     = github_repository.this.delete_branch_on_merge == true
    error_message = "merged branches must be deleted"
  }
}

run "wiki_and_projects_are_off_and_issues_are_on" {
  command = plan

  assert {
    condition     = github_repository.this.has_wiki == false && github_repository.this.has_projects == false
    error_message = "the wiki and projects must stay off"
  }

  assert {
    condition     = github_repository.this.has_issues == true
    error_message = "issues stay on: SECURITY.md names an issue as the fallback for a report"
  }
}

run "security_block_is_skipped_when_scanning_is_off" {
  command = plan

  variables {
    enable_secret_scanning = false
  }

  assert {
    condition     = length(github_repository.this.security_and_analysis) == 0
    error_message = "the security block must be omitted while enable_secret_scanning is false"
  }
}

run "secret_scanning_and_push_protection_are_enabled_by_default" {
  command = plan

  assert {
    condition     = github_repository.this.security_and_analysis[0].secret_scanning[0].status == "enabled"
    error_message = "secret scanning must be enabled"
  }

  assert {
    condition     = github_repository.this.security_and_analysis[0].secret_scanning_push_protection[0].status == "enabled"
    error_message = "push protection must be enabled"
  }
}

run "dependabot_alerts_are_on" {
  command = plan

  assert {
    condition     = github_repository_vulnerability_alerts.this.enabled == true && github_repository_dependabot_security_updates.this.enabled == true
    error_message = "Dependabot alerts and security updates must be on"
  }
}

# ---------------------------------------------------------------- ruleset

run "ruleset_is_on_by_default" {
  command = plan

  assert {
    condition     = length(github_repository_ruleset.main) == 1
    error_message = "main is protected now that the repository is public"
  }
}

run "ruleset_can_be_turned_off" {
  command = plan

  variables {
    manage_ruleset = false
  }

  assert {
    condition     = length(github_repository_ruleset.main) == 0
    error_message = "manage_ruleset = false must remove the ruleset"
  }
}

run "ruleset_requires_pull_requests_with_rebase_only" {
  command = plan

  variables {
    manage_ruleset = true
  }

  assert {
    condition     = github_repository_ruleset.main[0].enforcement == "active"
    error_message = "the ruleset must be active by default"
  }

  assert {
    condition     = github_repository_ruleset.main[0].rules[0].pull_request[0].allowed_merge_methods == tolist(["rebase"])
    error_message = "only rebase merge may be allowed"
  }

  assert {
    condition     = github_repository_ruleset.main[0].rules[0].pull_request[0].required_approving_review_count == 0
    error_message = "a single maintainer cannot require approvals"
  }

  assert {
    condition = (
      github_repository_ruleset.main[0].rules[0].deletion == true
      && github_repository_ruleset.main[0].rules[0].non_fast_forward == true
      && github_repository_ruleset.main[0].rules[0].required_linear_history == true
    )
    error_message = "main must block deletion and force pushes and keep a linear history"
  }
}

run "ruleset_has_no_bypass_actors" {
  command = plan

  variables {
    manage_ruleset = true
  }

  assert {
    condition     = length(github_repository_ruleset.main[0].bypass_actors) == 0
    error_message = "the ruleset must apply to everyone, including the owner"
  }
}

run "ruleset_requires_the_ci_job" {
  command = plan

  variables {
    manage_ruleset = true
  }

  assert {
    condition     = toset([for c in github_repository_ruleset.main[0].rules[0].required_status_checks[0].required_check : c.context]) == toset(["check"])
    error_message = "the required check must match the CI job name (check) exactly"
  }
}

run "break_glass_disables_the_ruleset" {
  command = plan

  variables {
    manage_ruleset      = true
    ruleset_enforcement = "disabled"
  }

  assert {
    condition     = github_repository_ruleset.main[0].enforcement == "disabled"
    error_message = "ruleset_enforcement must reach the ruleset"
  }
}

run "bad_enforcement_is_rejected" {
  command = plan

  variables {
    ruleset_enforcement = "evaluate"
  }

  expect_failures = [var.ruleset_enforcement]
}

# ---------------------------------------------------------------- actions

run "actions_require_sha_pins_and_an_allowlist" {
  command = plan

  assert {
    condition     = github_actions_repository_permissions.this.sha_pinning_required == true
    error_message = "SHA pinning must be required"
  }

  assert {
    condition     = github_actions_repository_permissions.this.allowed_actions == "selected"
    error_message = "only selected actions may run"
  }

  assert {
    condition     = github_actions_repository_permissions.this.allowed_actions_config[0].verified_allowed == false
    error_message = "verified creators are not trusted automatically"
  }

  assert {
    condition     = github_actions_repository_permissions.this.allowed_actions_config[0].github_owned_allowed == true
    error_message = "GitHub-owned actions (actions/checkout) must be allowed"
  }
}

run "workflow_token_is_read_only" {
  command = plan

  assert {
    condition     = github_workflow_repository_permissions.this.default_workflow_permissions == "read"
    error_message = "the default token must be read-only"
  }

  assert {
    condition     = github_workflow_repository_permissions.this.can_approve_pull_request_reviews == false
    error_message = "workflows must not approve pull requests"
  }
}

# ---------------------------------------------------------------- pages

run "pages_can_be_turned_off" {
  command = plan

  variables {
    manage_pages = false
  }

  assert {
    condition     = length(github_repository_pages.this) == 0
    error_message = "manage_pages = false must remove the Pages site"
  }
}

run "pages_is_built_by_the_workflow" {
  command = plan

  assert {
    condition     = github_repository_pages.this[0].build_type == "workflow"
    error_message = "the site is built by .github/workflows/pages.yml, not from a branch"
  }

  assert {
    condition     = github_repository_pages.this[0].repository == "socker"
    error_message = "Pages belongs to the socker repository"
  }
}
