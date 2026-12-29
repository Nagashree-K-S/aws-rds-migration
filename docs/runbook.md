# Runbook

Run everything from the project folder, in Git Bash or Linux.

## 1. Account safety (free)

1. Sign in as root once: turn on MFA and delete any root access keys.
2. Create an administrator in IAM Identity Center. Sign in with `aws configure sso`,
   then `export AWS_PROFILE=<name>`.
3. Set the budget and create the alert:

```bash
cp terraform/bootstrap/terraform.tfvars.example terraform/bootstrap/terraform.tfvars   # edit it
scripts/aws/bootstrap.sh      # refuses to run as root, or if root has no MFA
```

A budget sends an email. It does not stop spending, and it can be a day late.

## 2. Create the environment (charges start)

```bash
cp terraform/rds/terraform.tfvars.example terraform/rds/terraform.tfvars               # edit it
scripts/aws/up.sh             # shows the plan and asks first; takes about 15 minutes
scripts/aws/verify_private.sh
```

Confirm the SNS email, or the alarms reach nobody.

`verify_private.sh` matters even though Terraform manages the network:
`terraform plan` does not notice a firewall rule that somebody adds by hand.

## 3. Prepare the source

For a real server: set `wal_level = logical`, restart, and fill in `.env` from
`.env.example`. To use the sample database as the source:

```bash
local/cluster.sh up 100       # about 0.6 GB
{ echo TARGET_MODE=aws; grep -E '^(SOURCE_|APP_USER|REPL_)' .env.rehearsal; } > .env
```

Open the tunnel in a **second terminal** and leave it running:

```bash
scripts/aws/tunnel.sh
```

## 4. Copy and synchronize

```bash
scripts/01_preflight.sh
scripts/02_schema.sh
scripts/03_replicate.sh
scripts/status.sh             # unconfirmed should stay close to zero
```

Until cutover: **no schema changes** (they are not replicated), and do not leave
replication stopped, because the source keeps all WAL until RDS has read it.

## 5. Cutover

Before: tell the users, check `status.sh`, close every admin tool connected to the
source. To measure what the application sees, start `scripts/workload.sh run 600`
in a third terminal.

```bash
scripts/04_cutover.sh         # add --counts-only for a shorter outage
```

Validation is most of the outage, and it grows with the data. Locally, 614 MB took
11.4 s with checksums and 1.7 s with counts only. For a large database, use
`--counts-only` and run the full `validate.sh` in a quiet period before.

If anything fails before the application is enabled on RDS, the script returns it
to the source by itself. When it succeeds, point the application at RDS (the login
is in the Secrets Manager secret `rds-migration/app`), then:

```bash
touch .state/workload.stop
scripts/workload.sh verify    # nothing lost, and the longest gap
```

## 6. Roll back, or finish

RDS keeps the old server up to date after cutover, so both choices stay open:

```bash
scripts/rollback.sh           # return to the source, keeping all new data
scripts/05_finalize.sh        # or end the rollback window
```

Steps 7 and 8 still need the tunnel. After them, if you keep the database, set
`relay_enabled = false` and run `up.sh` to remove the relay.

## 7. Restore drill

Stop the workload first.

```bash
scripts/aws/restore_drill.sh  # snapshot, restore, compare every row, delete the copy
```

## 8. Failover test

```bash
scripts/aws/up.sh -var multi_az=true    # doubles the price; wait until "available"
scripts/aws/failover_test.sh
scripts/aws/up.sh                       # back to Single-AZ
```

## 9. Teardown

```bash
scripts/aws/teardown.sh                 # deletes the environment, then checks
scripts/aws/teardown.sh --all           # also the budget and the state bucket
```

Look at Billing again after 24 hours.

## When something goes wrong

| Symptom | Cause and action |
|---|---|
| `FreeTierRestrictionError` in `up.sh` | Free-plan limit. Set `backup_retention_days = 1` |
| Tunnel: `TargetNotConnected` | The relay needs a minute or two after it is created |
| Initial copy does not progress | Is the tunnel up? Then read the RDS log: `aws logs tail /aws/rds/instance/rds-migration/postgresql` (in Git Bash put `MSYS_NO_PATHCONV=1` in front) |
| `apply_errors` rises in `status.sh` | Usually a write or schema change made directly on the target. The log names the row. Fix it and replication continues |
| Slot shows `wal_status=lost` | RDS dropped WAL after 10 GB. Rolling back without loss is no longer possible; finalize |
| Reverse replication cannot read the certificate | PostgreSQL on the source runs as another user. Copy `.state/rds-ca.pem` somewhere it can read |
| Terraform state is locked after a crash | `terraform -chdir=terraform/rds force-unlock <ID from the message>` |

**Teardown without a tunnel:** the source may keep a subscription to a database
that is gone. On the source run:

```sql
ALTER SUBSCRIPTION mig_rev_sub DISABLE;
ALTER SUBSCRIPTION mig_rev_sub SET (slot_name = NONE);
DROP SUBSCRIPTION mig_rev_sub;
SELECT pg_drop_replication_slot('mig_sub');   -- if it exists: it holds WAL
```
