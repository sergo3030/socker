# GitHub Pages for the site in site/. The workflow .github/workflows/pages.yml builds and
# deploys it, so the build type is "workflow" (no branch is published).
#
# It is off while the repository is private (var.manage_pages): Pages on a private
# repository needs a paid GitHub plan. It is turned on when the repository goes public.
# Until the first deployment the site address returns 404.

resource "github_repository_pages" "this" {
  count = var.manage_pages ? 1 : 0

  repository = github_repository.this.name
  build_type = "workflow"
}
