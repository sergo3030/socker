variable "github_owner" {
  description = "GitHub user that owns the repository."
  type        = string
  default     = "sergo3030"
}

variable "repository_name" {
  description = "Name of the repository."
  type        = string
  default     = "socker"
}

variable "repository_description" {
  description = "Description of the repository."
  type        = string
  default     = "A small container runtime written in Bash, built to learn how containers work"
}

variable "visibility" {
  description = "Repository visibility. The repository was private until it went public (see README.md); public is the default now."
  type        = string
  default     = "public"

  validation {
    condition     = contains(["private", "public"], var.visibility)
    error_message = "visibility must be private or public."
  }
}

variable "enable_secret_scanning" {
  description = "Manage secret scanning and push protection. Needs a public repository (free) or a paid plan: leave false while the repository is private. When going public, apply with visibility public and false first, then apply again with true."
  type        = bool
  default     = true
}

variable "manage_ruleset" {
  description = "Create the ruleset that protects main. Rulesets on a private repository need a paid GitHub plan (not known for this account), so it stays off while the repository is private. Turn it on when the repository goes public."
  type        = bool
  default     = true
}

variable "manage_pages" {
  description = "Turn on GitHub Pages, built and deployed by .github/workflows/pages.yml. Pages on a private repository needs a paid GitHub plan (not known for this account), so it stays off while the repository is private. Turn it on when the repository goes public."
  type        = bool
  default     = true
}

variable "ruleset_enforcement" {
  description = "Enforcement of the main-branch ruleset. `disabled` is the break-glass: use it only to fix a broken required check."
  type        = string
  default     = "active"

  validation {
    condition     = contains(["active", "disabled"], var.ruleset_enforcement)
    error_message = "ruleset_enforcement must be active or disabled."
  }
}

variable "required_checks" {
  description = "Names of the CI jobs that must pass before a pull request can be merged. They are the job names of .github/workflows/ci.yml."
  type        = list(string)
  default     = ["check"]
}

variable "allowed_action_patterns" {
  description = "Third-party actions that workflows may use (GitHub-owned actions are always allowed). Add a pattern here before using a new action."
  type        = list(string)
  default     = []
}

variable "topics" {
  description = "Repository topics."
  type        = list(string)
  default     = ["bash", "containers", "container-runtime", "linux", "namespaces", "cgroups", "overlayfs", "nftables"]
}
