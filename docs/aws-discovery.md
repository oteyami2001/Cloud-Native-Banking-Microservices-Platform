# AWS discovery (Phase 0), public summary

Before anything was built, the target AWS account was inspected read-only with
`scripts/discover_aws.sh` and `scripts/check_scp_permissions.sh`, run by the owner in
AWS CloudShell on 2026-11-26. This page is the sanitized summary. Account identifiers,
organization and policy identifiers, role names and resources belonging to other
projects are deliberately omitted; the detailed results are kept private by the owner.

| Area | Finding | Effect on the design |
|---|---|---|
| Target | A dedicated sandbox account in `us-east-2`, accessed through a temporary administrator session (no long-lived keys) | The account ID is pinned in Terraform (`allowed_account_ids`) and in every workflow, so nothing can run against another account |
| Organization guardrails | The account is governed by organization service control policies (SCPs) | Never bypass SCPs; run the SCP pre-flight before any apply |
| GitHub OIDC | An account-level GitHub OIDC provider already existed | Reused, not duplicated (an account allows one provider per URL) |
| Existing workloads | No resources that could collide with `novabank-*` names | Clean slate |
| Audit trail | An existing account-level CloudTrail trail was already in place | The project does not create its own trail (`create_project_trail = false`) |
| Lambda concurrency | Enough unreserved concurrency for 10 functions | No reserved concurrency configured |
| Cost baseline | Month-to-date spend near zero | NovaBank costs are easy to attribute with the `Project` tag |

## SCP pre-flight

The simulator showed that the organization policy is **region-conditioned**: every action
the platform needs is allowed in `us-east-2`, and global services (IAM, CloudFront, Budgets)
are exempt. Deploying to another region would be denied, which is the intended guardrail.

## Design decisions that came from discovery

* Pin the account and region in Terraform and in the workflows (fail closed on mismatch).
* Reuse the existing GitHub OIDC provider and the existing account trail rather than
  creating account-level duplicates.
* Keep every project resource prefixed `novabank-` and tagged `Project`, so it can be
  found, costed and removed without touching anything else in the account.
