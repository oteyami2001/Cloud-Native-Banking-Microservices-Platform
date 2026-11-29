# Branch ruleset for `main` (F-02)

`main-protection.json` is a proposed **repository ruleset** for the default branch. It is
not applied automatically: GitHub reads rulesets from repository settings, not from files.
The owner imports it after review.

## What it enforces

| Rule | Effect |
|---|---|
| Restrict deletions | `main` cannot be deleted |
| Block force pushes (`non_fast_forward`) | History on `main` cannot be rewritten |
| Require a pull request | Every change to `main` goes through a pull request |
| Required approvals: **0** | The sole maintainer can merge their own pull requests. Raise to 1 when a second maintainer joins |
| Resolve review threads | Open review comments block the merge |
| Dismiss stale approvals | New commits reset any approval |
| Required status checks (strict) | The branch must be up to date with `main`, and all 10 checks below must pass |

Required checks (from `ci.yml` and `security-scan.yml`):

* Python services (lint, unit, contract, invariant, concurrency)
* Terraform fmt, validate and test (mocked providers)
* Frontend (typecheck, test, build)
* Bandit and dependency audit (BANK-SEC-014)
* Checkov and TFLint (BANK-SEC-013)
* Secret scanning (gitleaks)
* GitHub Actions security analysis (zizmor)
* Dependency review
* CodeQL (python)
* CodeQL (javascript-typescript)

`terraform-plan` is deliberately **not** required: it needs AWS and only runs when
Terraform files change.

No bypass actors are configured, so the repository admin is held to the same rules. If an
emergency path is ever needed, add the repository admin role as a bypass actor in
**pull request only** mode rather than removing the ruleset.

## How to apply (owner)

1. Repository → **Settings → Rules → Rulesets → New ruleset → Import a ruleset**.
2. Choose `.github/rulesets/main-protection.json`, review, and save with enforcement **Active**.
3. Confirm on **Settings → Branches** that `main` now shows as protected.

After this, changes reach `main` only through pull requests. Direct pushes are refused.

## Deployment environments (verify in Settings → Environments)

| Environment | Required reviewers | Prevent self-review | Deployment branches | Used by |
|---|---|---|---|---|
| `plan` | none | n/a | all branches (read-only role; pull requests need it) | terraform-plan, drift-detection (read-only role) |
| `dev` | the owner | **off** (sole maintainer; on would make approval impossible) | `main` only | terraform-apply, deploy-services, deploy-frontend |
| `cleanup` | the owner | **off** | `main` only | cleanup (terraform destroy) |

The AWS IAM trust policies independently restrict each privileged role to its GitHub
environment, so a workflow cannot reach the apply, deploy or cleanup role without passing
the environment's approval.
