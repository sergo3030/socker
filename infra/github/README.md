# infra/github

OpenTofu code for the settings of the `socker` repository on GitHub: the repository
itself, Dependabot, what Actions may do, the protection of `main` and GitHub Pages. It is
planned and applied **locally only**. CI cannot run it, because changing repository
settings needs an admin token, and no token is stored in GitHub. It follows the same
layout as the `infra/github` root of the devops-portfolio repository.

| File | What it manages |
| --- | --- |
| `repository.tf` | the repository (public), topics, merge methods (rebase only), Dependabot alerts, secret scanning when asked |
| `actions.tf` | Actions: selected actions only, every action pinned to a commit SHA, a read-only token, Dependabot security updates |
| `ruleset.tf` | the ruleset that protects `main` (pull requests only, the CI check must pass) |
| `pages.tf` | GitHub Pages for the site in `site/`, built and deployed by `.github/workflows/pages.yml` |
| `tests/` | `tofu test` with a mocked provider, no token and no network |

## Prerequisites

- OpenTofu 1.10 or newer (`tofu version`)
- `gh auth login` done: the token is read at run time with `gh auth token`
- No cloud login: the state is a local file, `terraform.tfstate` in this folder (see
  `backend.tf` for how to move it to the S3 bucket of the devops-portfolio root later)

## Check without credentials

```bash
tofu fmt -check -recursive
grep -q 'prevent_destroy = true' repository.tf
tofu init -backend=false -input=false
tofu validate
tofu test
```

## Plan and apply

PowerShell:

```powershell
$env:GITHUB_TOKEN = (gh auth token)
tofu init
tofu plan -out=tfplan
tofu apply tfplan
```

Read the plan before you apply it. The first apply creates the empty private
repository, so push the local history to it afterwards:

```bash
git remote add origin https://github.com/sergo3030/socker.git
git push -u origin main
```

## Going public

Done on 2026-11-30, in this order; the defaults in `variables.tf` now hold the public values. Step 1's
second apply planned no change: GitHub had already turned on secret scanning and push protection with the flip.
The steps stay here as the record. Four steps, in this order. Do not skip the check of `SECURITY.md`, which tells reporters
to use private vulnerability reporting.

1. Visibility only. GitHub rejects secret scanning and push protection in the same update
   that makes a private repository public (`422 Secret scanning is not available for this
   repository`), so the flip takes two applies:

   ```bash
   tofu plan -var visibility=public -out=tfplan   # visibility only
   tofu apply tfplan
   tofu plan -var visibility=public -var enable_secret_scanning=true -out=tfplan
   tofu apply tfplan
   ```

2. The ruleset and Pages: `tofu plan -var visibility=public -var enable_secret_scanning=true -var manage_ruleset=true -var manage_pages=true`.
   The CI check must have run at least once, or no pull request can be merged. From then on
   change the defaults in `variables.tf` to the new values, so a plain `tofu plan` shows no drift.
3. Settings the provider cannot manage, set once with `gh api` (taken from the devops-portfolio
   runbook, which used them; not run for this repository yet):
   - Private vulnerability reporting: `PUT /repos/sergo3030/socker/private-vulnerability-reporting`
   - Fork PR approval: `PUT /repos/sergo3030/socker/actions/permissions/fork-pr-contributor-approval`
     with `approval_policy=all_external_contributors`
4. Check the first public run of the workflows. The site is deployed by the next push to `main` that
   touches `site/`, or by hand: `gh workflow run pages.yml`. Its deploy job checks that the page served at
   `https://sergo3030.github.io/socker/` is the page that was built (`site/scripts/verify-site.sh`).

## Adding an action

Add its pattern to `allowed_action_patterns` in `variables.tf` in the same change that uses it,
apply that first, and pin the action to a full commit SHA in the workflow. The polish check
`tests/task11_polish.bats` fails for an action that is not pinned.

## State

The state is local and is not committed. Copy `terraform.tfstate` somewhere safe after each
apply, or move it to S3 (`backend.tf`). If it is lost, import the resources again:

```bash
tofu import github_repository.this socker
tofu import github_repository_vulnerability_alerts.this socker
tofu import github_actions_repository_permissions.this socker
tofu import github_workflow_repository_permissions.this socker
tofu import github_repository_dependabot_security_updates.this socker
```

With Pages on, also `tofu import 'github_repository_pages.this[0]' socker` (not tried).

The import ID of each resource is the repository name. Only the first two imports were used in the
devops-portfolio runbook; the other three are not tried. Reading the plan after an import shows what is missing.

## Safety

- `prevent_destroy` is on the repository. `tofu plan -destroy` fails with "Resource instance
  cannot be destroyed", so this root can never delete the repository.
- To retire the repository, remove it from state first (`tofu state rm github_repository.this`)
  and delete it deliberately.
- Merge method is rebase-and-merge only. Branches are deleted after a merge.
