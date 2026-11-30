output "repository_full_name" {
  description = "owner/name of the managed repository."
  value       = github_repository.this.full_name
}

output "repository_id" {
  description = "Numeric repository ID."
  value       = github_repository.this.repo_id
}

output "visibility" {
  description = "Visibility of the managed repository."
  value       = github_repository.this.visibility
}

output "pages_url" {
  description = "Address of the site once Pages is on; null while it is off."
  value       = var.manage_pages ? github_repository_pages.this[0].html_url : null
}
