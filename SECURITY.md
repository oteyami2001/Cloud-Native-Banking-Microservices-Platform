# Security policy

NovaBank Digital is a **portfolio project and a synthetic sandbox**. It holds no real
money, no real customer data and has no connection to payment networks. The AWS
environment it describes has been decommissioned; there are no live endpoints to test.

## Supported versions

Only the `main` branch is maintained. Fixes are made there; there are no releases.

## Reporting a vulnerability

Please report suspected vulnerabilities **privately** through GitHub:

1. Open the repository's **Security** tab.
2. Choose **Report a vulnerability** and describe the issue, the affected file or
   workflow, and how to reproduce it.

Please do not open a public issue or pull request for a security problem, and do not
include real credentials, personal data or exploit payloads aimed at third parties.

What to expect: an acknowledgement within 7 days and an assessment within 30 days. This
is a one-person project, so these are best-effort targets. There is no bug bounty.

## In scope

* Code in this repository: services, shared libraries, the frontend, scripts.
* Infrastructure as code under `terraform/`.
* GitHub Actions workflows under `.github/workflows/`, including anything that could
  expose credentials, cloud identifiers or deployment approvals.
* Committed secrets or sensitive identifiers.

## Out of scope

* Testing against any AWS account or cloud resource. Do not scan, probe or attempt to
  access cloud infrastructure; report the code path instead.
* Denial of service, social engineering and physical attacks.
* Findings that depend only on outdated third-party versions with no exploitable path
  here (Dependabot tracks these).

## Good-faith research

If you act in good faith, stay within the scope above, avoid privacy violations and give
reasonable time to fix an issue before disclosing it, the maintainer will not pursue or
support action against you.
