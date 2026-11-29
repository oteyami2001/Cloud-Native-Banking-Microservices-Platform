"""Supply-chain and pipeline guardrails (BANK-SEC-015/016/017)."""

from __future__ import annotations

import re
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = sorted((ROOT / ".github" / "workflows").glob("*.yml"))
PRIVILEGED_ROLES = ("novabank-github-apply", "novabank-github-deploy", "novabank-github-cleanup")


def _load(path: Path) -> dict:
    doc = yaml.safe_load(path.read_text())
    doc["on"] = doc.pop(True, doc.get("on"))  # YAML 1.1 parses `on` as True
    return doc


def test_all_third_party_actions_are_pinned_to_commit_shas():
    for wf in WORKFLOWS:
        for line in wf.read_text().splitlines():
            m = re.search(r"uses:\s*([^\s#]+)", line)
            if not m or m.group(1).startswith("./"):
                continue
            ref = m.group(1).split("@")[1]
            assert re.fullmatch(r"[0-9a-f]{40}", ref), f"{wf.name}: {m.group(1)} is not pinned to a SHA"


def test_workflows_default_to_read_only_permissions():
    for wf in WORKFLOWS:
        assert _load(wf)["permissions"] == {"contents": "read"}, wf.name


def test_privileged_roles_only_used_in_protected_environments():
    for wf in WORKFLOWS:
        doc = _load(wf)
        for name, job in doc["jobs"].items():
            text = yaml.safe_dump(job)
            if any(role in text for role in PRIVILEGED_ROLES):
                assert job.get("environment") in {"dev", "cleanup", "${{ inputs.environment }}"}, f"{wf.name}:{name}"
                assert "pull_request" not in doc["on"], f"{wf.name} exposes a privileged role to pull requests"


def test_no_static_aws_credentials_in_workflows():
    for wf in WORKFLOWS:
        text = wf.read_text()
        assert "aws-access-key-id" not in text and "AWS_SECRET_ACCESS_KEY" not in text, wf.name


def test_checkout_does_not_persist_credentials():
    for wf in WORKFLOWS:
        for job in _load(wf)["jobs"].values():
            for step in job.get("steps", []):
                if str(step.get("uses", "")).startswith("actions/checkout@"):
                    assert step.get("with", {}).get("persist-credentials") is False, wf.name


def test_cleanup_requires_confirmation_phrase():
    doc = _load(ROOT / ".github" / "workflows" / "cleanup.yml")
    assert "inputs.confirm == 'destroy-novabank-dev'" in doc["jobs"]["destroy"]["if"]


def test_apply_verifies_plan_integrity():
    text = (ROOT / ".github" / "workflows" / "terraform-apply.yml").read_text()
    assert "sha256sum -c tfplan.sha256" in text and "planned_commit" in text


def test_apply_verifies_plan_provenance_from_main():
    text = (ROOT / ".github" / "workflows" / "terraform-apply.yml").read_text()
    assert "gh attestation verify tfplan" in text
    assert ".github/workflows/terraform-plan.yml" in text and "--source-ref refs/heads/main" in text
    assert '["Metadata"]["sha256"]' in text  # S3 object hash must match the plan run's hash


def test_no_sensitive_terraform_files_in_public_artifacts():
    """F-01: plans, plan text and outputs contain ARNs and account IDs; never upload them to GitHub."""
    forbidden = ("tfplan.txt", "/tfplan\n", "platform-outputs", "terraform.tfstate", "drift.txt", "apply.log")
    for wf in WORKFLOWS:
        for job in _load(wf)["jobs"].values():
            for step in job.get("steps", []):
                if str(step.get("uses", "")).startswith("actions/upload-artifact@"):
                    paths = str(step.get("with", {}).get("path", "")) + "\n"
                    for item in forbidden:
                        assert item not in paths, f"{wf.name} uploads {item.strip()} as a public artifact"


def test_plan_and_apply_output_kept_out_of_public_logs():
    plan = (ROOT / ".github" / "workflows" / "terraform-plan.yml").read_text()
    apply = (ROOT / ".github" / "workflows" / "terraform-apply.yml").read_text()
    drift = (ROOT / ".github" / "workflows" / "drift-detection.yml").read_text()
    assert "> plan.log 2>&1" in plan and "scripts/plan_summary.py" in plan
    assert "tail -n 40 tfplan.txt" not in plan
    assert "> apply.log 2>&1" in apply
    assert "scripts/plan_summary.py" in drift and "head -100" not in drift


def test_every_inline_checkov_skip_is_catalogued():
    catalogue = yaml.safe_load((ROOT / "policies" / "exceptions" / "checkov.yaml").read_text())
    documented = {e["check_id"] for e in catalogue["exceptions"]}
    found = set()
    for tf in (ROOT / "terraform").rglob("*.tf"):
        found |= set(re.findall(r"#checkov:skip=(CKV2?_AWS_\d+):", tf.read_text()))
    assert found <= documented, sorted(found - documented)
    assert all(e.get("reason") and e.get("review_by") for e in catalogue["exceptions"])


def test_account_id_only_from_a_masked_secret():
    """F-01: repository variables are printed in clear text in public logs; secrets are masked."""
    for wf in WORKFLOWS:
        text = wf.read_text()
        assert "vars.AWS_ACCOUNT_ID" not in text, f"{wf.name} reads the account ID from a clear-text variable"
        if "role-to-assume" in text:
            assert "secrets.AWS_ACCOUNT_ID" in text, wf.name
