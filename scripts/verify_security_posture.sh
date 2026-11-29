#!/usr/bin/env bash
# Read-only AWS security verification for NovaBank Digital (Phase 4).
#
# Checks the retained bootstrap (state and artifact buckets, GitHub OIDC provider and
# roles), confirms the application environment is decommissioned, and lists anything
# still billable. Every call is a Get/List/Describe; nothing is created, changed or
# deleted. The account ID is replaced by <account> in the output so it can be shared.
#
# Usage (AWS CloudShell, us-east-2):
#   bash scripts/verify_security_posture.sh | tee posture.md
set -uo pipefail
export AWS_PAGER=""
REGION="${AWS_REGION:-us-east-2}"
PREFIX="novabank"
APP="novabank-dev"

ACCOUNT=$(aws sts get-caller-identity --query Account --output text 2>/dev/null) || { echo "No AWS credentials. Run this in AWS CloudShell."; exit 2; }
STATE="novabank-tfstate-${ACCOUNT}-${REGION}"
ARTIFACTS="novabank-artifacts-${ACCOUNT}-${REGION}"
pass=0; fail=0; info=0; unchecked=0

redact() { sed -e "s/${ACCOUNT}/<account>/g"; }
ok()   { echo "- PASS: $*" | redact; pass=$((pass+1)); }
bad()  { echo "- **FAIL: $***" | redact; fail=$((fail+1)); }
note() { echo "- INFO: $*" | redact; info=$((info+1)); }
nc()   { echo "- NOT CHECKED: $* (the AWS call failed)" | redact; unchecked=$((unchecked+1)); }
q()    { aws "$@" 2>/dev/null; }   # quiet read-only call; non-zero exit on failure

echo "# NovaBank security posture (read-only) — $(date -u +%Y-%m-%dT%H:%MZ)"
echo
echo "Account: \`…${ACCOUNT: -4}\`, region: \`${REGION}\`"

# ------------------------------------------------------------------ 1. Buckets
for b in "$STATE" "$ARTIFACTS"; do
  label=$([ "$b" = "$STATE" ] && echo "Terraform state bucket" || echo "Artifact bucket")
  echo; echo "## ${label}"
  if ! q s3api head-bucket --bucket "$b" >/dev/null; then bad "${label} not found or not accessible"; continue; fi
  ok "exists (retained by design)"
  v=$(q s3api get-bucket-versioning --bucket "$b" --query Status --output text) && { [ "$v" = "Enabled" ] && ok "versioning Enabled" || bad "versioning is ${v:-off}"; } || nc "versioning"
  e=$(q s3api get-bucket-encryption --bucket "$b" --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output text) \
    && { [ "$e" = "aws:kms" ] && ok "default encryption SSE-KMS" || bad "default encryption is ${e}"; } || nc "encryption"
  p=$(q s3api get-public-access-block --bucket "$b" --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,IgnorePublicAcls,BlockPublicPolicy,RestrictPublicBuckets]' --output text) \
    && { [ "$(echo "$p" | tr '\t' '\n' | grep -c True)" = "4" ] && ok "all four public access blocks on" || bad "public access block incomplete: ${p}"; } || nc "public access block"
  s=$(q s3api get-bucket-policy-status --bucket "$b" --query PolicyStatus.IsPublic --output text) && { [ "$s" = "False" ] && ok "bucket policy is not public" || bad "bucket policy is PUBLIC"; } || nc "policy status"
  pol=$(q s3api get-bucket-policy --bucket "$b" --query Policy --output text) && { echo "$pol" | grep -Eq '"aws:SecureTransport" *: *"false"' && ok "TLS-only policy (deny aws:SecureTransport=false)" || bad "no TLS-only deny statement"; } || nc "bucket policy"
  o=$(q s3api get-bucket-ownership-controls --bucket "$b" --query 'OwnershipControls.Rules[0].ObjectOwnership' --output text) && { [ "$o" = "BucketOwnerEnforced" ] && ok "ACLs disabled (BucketOwnerEnforced)" || bad "object ownership ${o}"; } || nc "ownership controls"
  l=$(q s3api get-bucket-lifecycle-configuration --bucket "$b" --query 'length(Rules)' --output text) && note "${l} lifecycle rule(s)" || note "no lifecycle configuration"
  stats=$(q s3api list-object-versions --bucket "$b" --query '[length(Versions || `[]`), sum(Versions[].Size || `[0]`), length(DeleteMarkers || `[]`)]' --output text) \
    && note "$(echo "$stats" | awk '{printf "%s object versions, %.1f MB, %s delete markers", $1, $2/1048576, $3}')" || nc "object inventory"
  if [ "$b" = "$ARTIFACTS" ]; then
    pl=$(q s3api list-objects-v2 --bucket "$b" --prefix plans/ --query 'KeyCount' --output text) && note "${pl} object(s) under plans/ (F-01 private plan store)" || true
  fi
done

# Terraform state contents (read into memory only; nothing is written to disk)
echo; echo "## Terraform state"
for key in novabank/bootstrap/terraform.tfstate novabank/dev/terraform.tfstate; do
  n=$(q s3 cp "s3://${STATE}/${key}" - | python3 -c 'import json,sys; d=json.load(sys.stdin); print(len([r for r in d.get("resources",[]) if r.get("mode")=="managed"]))' 2>/dev/null) \
    && note "\`${key}\`: ${n} managed resources tracked" || note "\`${key}\`: not present or not readable"
done
if lk=$(q s3api list-objects-v2 --bucket "$STATE" --query "Contents[?ends_with(Key, '.tflock')].Key" --output text); then
  { [ -z "$lk" ] || [ "$lk" = "None" ]; } && ok "no stale Terraform lock files" || bad "stale lock file(s) present"
else nc "Terraform lock files"; fi

# ------------------------------------------------------------------ 2. GitHub OIDC
echo; echo "## GitHub OIDC provider"
prov=$(q iam list-open-id-connect-providers --query "OpenIDConnectProviderList[?ends_with(Arn, 'token.actions.githubusercontent.com')].Arn | [0]" --output text)
if [ -n "$prov" ] && [ "$prov" != "None" ]; then
  ok "provider exists (shared account-level provider)"
  cl=$(q iam get-open-id-connect-provider --open-id-connect-provider-arn "$prov" --query 'ClientIDList' --output text)
  [ "$cl" = "sts.amazonaws.com" ] && ok "audience restricted to sts.amazonaws.com" || bad "unexpected client IDs: ${cl}"
else
  bad "GitHub OIDC provider not found (GitHub roles cannot be assumed)"
fi

# ------------------------------------------------------------------ 3. GitHub roles
echo; echo "## GitHub roles"
for r in plan apply deploy cleanup; do
  role="${PREFIX}-github-${r}"
  doc=$(q iam get-role --role-name "$role" --query 'Role.AssumeRolePolicyDocument' --output json) || { bad "${role} missing"; continue; }
  out=$(DOC="$doc" python3 - "$role" "$r" <<'PY'
import json, os, sys
role, kind = sys.argv[1], sys.argv[2]
d = json.loads(os.environ["DOC"])
stmts = d.get("Statement", [])
problems = []
for s in stmts:
    if s.get("Effect") != "Allow": continue
    if s.get("Action") not in ("sts:AssumeRoleWithWebIdentity", ["sts:AssumeRoleWithWebIdentity"]): problems.append("action %s" % s.get("Action"))
    fed = str(s.get("Principal", {}).get("Federated", ""))
    if not fed.endswith("token.actions.githubusercontent.com"): problems.append("principal is not the GitHub OIDC provider")
    cond = s.get("Condition", {})
    eq = cond.get("StringEquals", {})
    if eq.get("token.actions.githubusercontent.com:aud") != "sts.amazonaws.com": problems.append("aud not pinned")
    subs = eq.get("token.actions.githubusercontent.com:sub")
    if subs is None or any("*" in x for x in ([subs] if isinstance(subs, str) else subs)) or "StringLike" in cond:
        problems.append("sub not pinned exactly (wildcard or StringLike)")
    subs = [subs] if isinstance(subs, str) else (subs or [])
    expected_env = {"plan": None, "apply": "environment:dev", "deploy": "environment:dev", "cleanup": "environment:cleanup"}[kind]
    if expected_env and not all(x.endswith(expected_env) for x in subs): problems.append("privileged role not limited to %s" % expected_env)
    print("- INFO: %s trusted subjects: %s" % (role, ", ".join("`%s`" % x.split(":", 1)[1] for x in subs)))
print(("- **FAIL: %s trust policy: %s**" % (role, "; ".join(problems))) if problems else ("- PASS: %s trust policy pinned (aud, exact sub, GitHub provider only)" % role))
sys.exit(1 if problems else 0)
PY
)
  rc=$?
  echo "$out" | redact
  [ $rc -eq 0 ] && pass=$((pass+1)) || fail=$((fail+1))
  ms=$(q iam get-role --role-name "$role" --query 'Role.MaxSessionDuration' --output text) && { [ "$ms" -le 3600 ] && ok "${role} max session ${ms}s" || bad "${role} max session ${ms}s"; }
  inl=$(q iam list-role-policies --role-name "$role" --query 'PolicyNames' --output text); att=$(q iam list-attached-role-policies --role-name "$role" --query 'AttachedPolicies[].PolicyName' --output text)
  note "${role} inline: ${inl:-none}; attached: ${att:-none}"
  if [ "$r" = "plan" ]; then
    if pd=$(q iam get-role-policy --role-name "$role" --policy-name terraform-state-read --query PolicyDocument --output json); then
      echo "$pd" | grep -q DenyObjectReadsOutsideProjectState && ok "plan role denied S3 object reads outside project state" || bad "plan role read restriction missing"
      echo "$pd" | grep -q StoreReviewedPlans && note "plan role can store plans under plans/ (F-01 bootstrap update applied)" || note "plan role cannot yet store plans privately (F-01 bootstrap update not applied)"
    else nc "plan role inline policy"; fi
  fi
  if [ "$r" != "plan" ]; then
    if [ "$r" != "deploy" ]; then
      if ad=$(q iam get-role-policy --role-name "$role" --policy-name project-infrastructure --query PolicyDocument --output json); then
        echo "$ad" | grep -q ProtectGitHubRoles && ok "${role} cannot modify the GitHub roles" || bad "${role} lacks the ProtectGitHubRoles deny"
      else nc "${role} project-infrastructure policy"; fi
    fi
  fi
done

# ------------------------------------------------------------------ 4. Boundaries
echo; echo "## Permissions boundaries"
if bp=$(q iam list-policies --scope Local --query "Policies[?starts_with(PolicyName, '${APP}-')].PolicyName" --output text); then
  [ -z "$bp" ] && ok "application boundary policy removed with the environment" || bad "application policies remain: ${bp}"
else nc "local IAM policies"; fi
if svc=$(q iam list-roles --query "Roles[?starts_with(RoleName, '${APP}-')].RoleName" --output text); then
  [ -z "$svc" ] && ok "no application service roles remain" || bad "service roles remain: ${svc}"
else nc "IAM roles"; fi
note "GitHub roles have no permissions boundary by design; they are limited by inline policies and explicit denies"

# ------------------------------------------------------------------ 5. Decommission
echo; echo "## Application decommissioned (${APP})"
check() { # label, command... (command prints names)
  local label="$1"; shift; local out
  if ! out=$("$@" 2>/dev/null); then nc "$label"; return; fi
  out=$(echo "$out" | tr '\t' '\n' | grep -E "${APP}" || true)
  [ -z "$out" ] && ok "${label}: none" || bad "${label} remaining: $(echo "$out" | tr '\n' ' ')"
}
check "Lambda functions"     aws lambda list-functions --region "$REGION" --query "Functions[].FunctionName" --output text
check "DynamoDB tables"      aws dynamodb list-tables --region "$REGION" --query TableNames --output text
check "HTTP APIs"            aws apigatewayv2 get-apis --region "$REGION" --query "Items[].Name" --output text
check "Cognito user pools"   aws cognito-idp list-user-pools --max-results 60 --region "$REGION" --query "UserPools[].Name" --output text
check "SQS queues"           aws sqs list-queues --region "$REGION" --queue-name-prefix "$APP" --query QueueUrls --output text
check "SNS topics"           aws sns list-topics --region "$REGION" --query "Topics[].TopicArn" --output text
check "EventBridge buses"    aws events list-event-buses --region "$REGION" --query "EventBuses[].Name" --output text
check "EventBridge rules"    aws events list-rules --region "$REGION" --name-prefix "$APP" --query "Rules[].Name" --output text
check "EventBridge archives" aws events list-archives --region "$REGION" --name-prefix "$APP" --query "Archives[].ArchiveName" --output text
check "CloudWatch alarms"    aws cloudwatch describe-alarms --region "$REGION" --alarm-name-prefix "$APP" --query "MetricAlarms[].AlarmName" --output text
check "CloudWatch dashboards" aws cloudwatch list-dashboards --region "$REGION" --dashboard-name-prefix "$APP" --query "DashboardEntries[].DashboardName" --output text
check "Lambda log groups"    aws logs describe-log-groups --region "$REGION" --log-group-name-prefix "/aws/lambda/${APP}" --query "logGroups[].logGroupName" --output text
check "API log groups"       aws logs describe-log-groups --region "$REGION" --log-group-name-prefix "/aws/apigateway/${APP}" --query "logGroups[].logGroupName" --output text
check "S3 buckets"           aws s3api list-buckets --query "Buckets[].Name" --output text
check "Budgets"              aws budgets describe-budgets --account-id "$ACCOUNT" --query "Budgets[].BudgetName" --output text
cf=$(q cloudfront list-distributions --query "DistributionList.Items[?contains(join(',', Origins.Items[].DomainName), '${APP}')].Id" --output text) \
  && { [ -z "$cf" ] || [ "$cf" = "None" ] && ok "CloudFront distributions: none" || bad "CloudFront distribution remaining"; } || nc "CloudFront distributions"
for reg in "$REGION" us-east-1; do
  t=$(q resourcegroupstaggingapi get-resources --region "$reg" --tag-filters "Key=Project,Values=Cloud-Native-Banking-Microservices-Platform" --query "ResourceTagMappingList[].ResourceARN" --output text) || { nc "tagged resources (${reg})"; continue; }
  app=$(echo "$t" | tr '\t' '\n' | grep -v -E "novabank-(tfstate|artifacts)-" | grep -c . || true)
  ret=$(echo "$t" | tr '\t' '\n' | grep -c -E "novabank-(tfstate|artifacts)-" || true)
  [ "$app" = "0" ] && ok "tagged resources in ${reg}: ${ret} retained bootstrap bucket(s), 0 application resources" \
    || bad "tagged resources in ${reg}: ${app} application resource(s) still tagged (some may be deleted resources the tagging index has not dropped yet)"
done

# ------------------------------------------------------------------ 6. Billable
echo; echo "## Remaining billable items"
note "S3: the two bootstrap buckets above (storage and requests only; size shown per bucket)"
note "IAM roles, the OIDC provider and bucket policies have no charge"
note "CloudWatch custom metrics stop billing once no new data points are published"
note "DynamoDB PITR backups were deleted with the tables"

echo; echo "## Summary"
echo "PASS ${pass} · FAIL ${fail} · INFO ${info} · NOT CHECKED ${unchecked}"
