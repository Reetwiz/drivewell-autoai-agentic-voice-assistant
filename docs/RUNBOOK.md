# Runbook

## Offline validation

Use Python 3.12 and Terraform 1.17.x. Run the validation commands in the [README](../README.md); the [CI workflow](../.github/workflows/validate.yml) runs the same checks. Mocked Terraform tests do not create AWS resources.

The six Markdown files in [embedding/kb/](../embedding/kb/) are runtime policy inputs, not disposable documentation. Keep them with the image sources.

## Terraform structure

[terraform/](../terraform/) is the deployment root. Its eight typed modules separate data, container images,
secrets, guardrails, RAG networking/search, agent/Gateway, contact center, and observability/budget.
The root preserves the outputs consumed by scripts. Contact-center and agent resources exchange narrow
outputs without module-wide dependencies, preserving the tools → Gateway → Runtime → Lex dependency graph.
The refactor was performed with **zero managed resources** in the local state. Do not copy this layout over
a different live state and apply: resource addresses changed to module addresses, so a live migration needs
reviewed moved blocks first. Local state and its backups remain ignored.

## Before deploying

- The 17 December capture deployment was destroyed after evidence collection; 148 managed entries were
  removed and 56 direct-service/state/preservation checks passed. The explicitly reused Cases domain
  and original NMC template survived unchanged. Screenshots show the working system before teardown.
- The provider and scripts deliberately restrict the AWS account and Singapore region. A clone is not permission to change that account or use another participant's resources. Export `DRIVEWELL_ACCOUNT_ID` (the scripts refuse to run without it and pass it to the provider as `account_id`). Review account guards before adapting this project to an independently authorized account.
- Authenticate through your approved AWS CLI credential mechanism. Never commit credentials, local variable files, Terraform plans, or state.
- Install AWS CLI v2, Docker, Terraform, Python, and the Python dependencies used by tests/evaluation. Docker must support building the ARM64 agent and AMD64 embedding image.
- Copy [terraform.tfvars.example](../terraform/terraform.tfvars.example) to `terraform/terraform.tfvars` if overrides are needed. Never copy another deployment's resource IDs or state.
- Establish current project spend and export `DW_PENDING_COST_USD` as the estimated unposted/untagged project usage. Do not assume it is zero.
- Stop new paid tests at $24 to reserve $6 of the $30 limit for lag and cleanup. Budget alerts do not enforce a hard cap.
- By default, create a dedicated Cases domain. If the account owner explicitly authorizes reuse, set
  `existing_cases_domain_id` in ignored local variables. Preflight verifies that it is active. The stack
  creates only its own namespaced fields, layout, template, and association; it never imports, retags, or
  deletes the existing domain or its previous resources. Record any inherited naming/tagging exception.

## Deploy and test

From the repository root:

```bash
export AWS_REGION=ap-southeast-1
terraform -chdir=terraform init -input=false
scripts/deploy.sh
```

The wrapper performs preflight, checks the exact saved plan, asks for confirmation, and runs post-deployment checks. It permits creates/no-ops only. If ownership, quotas, collisions, or an update/replacement fail a guard, stop for review; do not bypass the guard with raw Terraform apply.

Preflight includes a small real model request; deployment and live evaluation incur charges.

After deployment:

1. Use the new Terraform outputs for console URLs and the test number. Verify the vector host is reachable and the six policies are indexed.
2. Sign in to the project Connect workspace and test the personalized greeting. Use a separate available advisor for escalation tests; self-dial alone does not demonstrate a human answering.
3. Confirm an appointment by reading its exact plate, date/time, and contact ID directly from DynamoDB, not only the spoken response.
4. Test denied topics, an emergency, and after-hours behavior. Retain the contact IDs privately.

```bash
python3 eval/run_eval.py --reset
scripts/verify_booking.sh SKA1234B
scripts/trace_call.sh CONTACT_ID
scripts/call_cost.sh CONTACT_ID
```

`--reset` mutates the owned demo tables. Use only a verified project deployment. Lex evaluation is text-based and does not replace voice testing.

For fault-injection evaluation, set the fault through [fault_inject.sh](../scripts/fault_inject.sh), run S18, and always restore the switch to `none`. Confirm from logs that the failing tool was actually invoked.

## Cost control and teardown

```bash
scripts/qdrant_stop.sh
# Resume only when needed:
scripts/qdrant_start.sh
# After evaluation and saving private evidence:
scripts/destroy.sh
```

Stopping EC2 does not stop every charge. Disable idle warm-up, release the test number during teardown, and verify state plus service-specific resource absence. A stale tag index is not proof of a running resource, and a successful Terraform apply is not proof every wrapper check passed.

Keep all raw captures and final billing reconciliation under gitignored `local/`. Reconcile delayed and untagged project charges after teardown; per-call token estimates are not the total AWS bill.

## Troubleshooting

- **Phone number unavailable:** stop and review availability/quotas. Chat-only rehearsal is not a voice-call pass.
- **Policy search fails:** check the owned EC2 instance, Qdrant health, and index before retrying.
- **Escalation waits:** verify the separate advisor is available; a Case alone does not prove a human answered.
- **Credentials expired:** refresh your approved CLI session and retry; never paste credentials into source or logs.
- **TLS-inspecting proxy:** use your organization's trusted CA bundle rather than disabling TLS verification.
- **Destroy waits on Lambda ENIs:** preserve state and inspect exact ownership. Never force-detach an AWS-managed interface or delete another deployment.

The former deployment workflow is archived locally: it requires the old repository identity, a dedicated self-hosted runner, a persistent checkout/state, a protected environment, and an OIDC deployment role. It is intentionally not an active workflow here.
