# PostgreSQL migration to AWS RDS

Moves a PostgreSQL database from a company server to a private, encrypted RDS
instance. The application stops for seconds, not hours, and can go back to the
old server without losing data.

**Status:** the migration is tested end to end on local PostgreSQL 17. The AWS
part is tested against an emulator, and has **not yet run in a real account**.

```mermaid
flowchart LR
  subgraph office["Company server"]
    app[Application] --> src[(Source<br/>PostgreSQL)]
    tun[tunnel.sh]
  end
  subgraph vpc["AWS VPC"]
    relay["Relay (t4g.nano)<br/>nothing can connect in"]
    subgraph private["Private subnets, no internet route"]
      rds[(RDS PostgreSQL)]
    end
  end
  tun <-- "SSH inside Systems Manager" --> relay
  src --- tun
  relay <-- "5432 / 5433" --> rds
  src == "forward replication" ==> rds
  rds -. "reverse replication, after cutover" .-> src
```

## Results so far (local, Windows laptop)

| Test | Result |
|---|---|
| Cutover, 614 MB, 5.1 million rows, every row checksummed | 14.4 s outage |
| Switch back, same data, row counts only | 5.0 s outage |
| Three switches while an application writes (15 MB) | no acknowledged order lost |
| One changed value on the target | found; cutover undid itself |

These are not AWS numbers. Network delay adds to them, so measure again there.

## Try it now: no AWS account, no cost

Needs Bash (Git Bash on Windows) and the PostgreSQL 17 programs on `PATH`.

```bash
tests/rehearsal.sh        # all tests, about 1.5 minutes
```

Or step by step:

```bash
local/cluster.sh up 10                          # two local servers with sample data
export MIGRATION_ENV="$PWD/.env.rehearsal"
scripts/01_preflight.sh                         # can this database be moved?
scripts/02_schema.sh                            # roles and schema
scripts/03_replicate.sh                         # copy the data, then stay in sync
scripts/status.sh
scripts/validate.sh                             # counts and checksums
scripts/04_cutover.sh                           # move the application
scripts/rollback.sh                             # and back, without data loss
local/cluster.sh destroy
```

## Run it in AWS

Follow [docs/runbook.md](docs/runbook.md). Cost is about **$0.03 an hour**, or
$25 if left on for a month: see [docs/cost.md](docs/cost.md).

## Prerequisites for AWS

| Program | Windows |
|---|---|
| Terraform 1.11 or later | `winget install Hashicorp.Terraform` |
| AWS CLI v2 | `winget install Amazon.AWSCLI` |
| Session Manager plugin | `winget install Amazon.SessionManagerPlugin` |
| PostgreSQL 17 | `winget install PostgreSQL.PostgreSQL.17`, then add its `bin` folder to `PATH` |
| jq | `winget install jqlang.jq` |

## Folders

| Path | Contents |
|---|---|
| `scripts/` | The migration, in numbered steps. The same scripts run locally and against RDS |
| `scripts/aws/` | Create, connect, verify, restore drill, failover test, teardown |
| `terraform/bootstrap/` | Budget alert and state bucket |
| `terraform/rds/` | Network, relay, database, secrets, alarms, and tests |
| `sql/`, `local/`, `tests/` | Sample database, local servers, end-to-end tests |
| `docs/` | [Runbook](docs/runbook.md), [decisions](docs/decisions.md), [cost](docs/cost.md) |

## License

[MIT](LICENSE)
