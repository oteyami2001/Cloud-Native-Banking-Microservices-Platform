"""The public plan summary must contain counts only (F-01)."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

PLAN = {
    "resource_changes": [
        {
            "address": "module.platform.aws_s3_bucket.site",
            "mode": "managed",
            "type": "aws_s3_bucket",
            "name": "site",
            "change": {
                "actions": ["create"],
                "after": {"bucket": "novabank-dev-site-123456789012", "arn": "arn:aws:s3:::novabank-dev-site-123456789012"},
            },
        },
        {
            "address": 'module.platform.aws_lambda_function.this["ledger"]',
            "mode": "managed",
            "type": "aws_lambda_function",
            "name": "this",
            "change": {"actions": ["update"], "after": {"role": "arn:aws:iam::123456789012:role/novabank-dev-ledger"}},
        },
        {
            "address": "aws_sqs_queue.old",
            "mode": "managed",
            "type": "aws_sqs_queue",
            "name": "old",
            "change": {"actions": ["delete", "create"]},
        },
        {"address": "aws_iam_role.gone", "mode": "managed", "type": "aws_iam_role", "name": "gone", "change": {"actions": ["delete"]}},
        {"address": "aws_kms_key.same", "mode": "managed", "type": "aws_kms_key", "name": "same", "change": {"actions": ["no-op"]}},
        {
            "address": "data.aws_caller_identity.current",
            "mode": "data",
            "type": "aws_caller_identity",
            "name": "current",
            "change": {"actions": ["read"]},
        },
    ],
    "output_changes": {"platform": {"after": {"api_endpoint": "https://abc123.execute-api.us-east-2.amazonaws.com"}}},
}


def test_counts_by_action_and_type():
    import plan_summary

    s = plan_summary.summarize(PLAN)
    assert s["totals"] == {"create": 1, "update": 1, "replace": 1, "delete": 1}
    assert set(s["by_type"]) == {"aws_s3_bucket", "aws_lambda_function", "aws_sqs_queue", "aws_iam_role"}


def test_output_has_no_names_arns_or_account_ids(tmp_path):
    f = tmp_path / "plan.json"
    f.write_text(json.dumps(PLAN))
    cmd = [sys.executable, str(ROOT / "scripts" / "plan_summary.py"), str(f)]
    out = subprocess.run(cmd, capture_output=True, text=True, check=True).stdout
    assert "1 to add, 1 to change, 1 to replace, 1 to destroy" in out
    for leak in ("123456789012", "arn:aws", "novabank-dev", "module.platform", "execute-api", "ledger", "site"):
        assert leak not in out, leak


def test_no_changes():
    import plan_summary

    assert "No changes." in plan_summary.to_markdown(plan_summary.summarize({"resource_changes": []}))
