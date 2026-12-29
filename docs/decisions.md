# Decisions

**Logical replication, not dump and restore or DMS.** A dump stops the application
for the whole copy. DMS adds a paid server and converts data types, which
PostgreSQL to PostgreSQL does not need. The price: sequences, schema changes and
large objects are not replicated. The scripts copy sequences at cutover, and
preflight stops on large objects and tables without a key.

**Reverse replication after cutover.** Without it, going back means losing every
write since cutover. It starts while writes are stopped, so nothing is missed.

**Block the application's login, not `default_transaction_read_only`.** A session can
turn read-only off again. A role that cannot log in, with its sessions closed,
cannot write. The scripts also refuse to start while any other session is open.

**Wait for a log position, not for "lag = 0".** After writes stop, a marker is
committed. Cutover continues when RDS confirms it has stored that position.

**A relay over Systems Manager, not a VPN or a public database.** RDS must open
a connection to the source, which sits behind a home or office router. The relay
dials out, so no port is open to the internet and no SSH key is stored. For a
permanent link, use a Site-to-Site VPN or Direct Connect.

- The relay has a public address, used only for outbound traffic. A NAT gateway
  or three interface endpoints would avoid that and cost many times more.
- Between RDS and the relay, traffic stays in the VPC but is only encrypted if the
  source has TLS. Then set `SOURCE_SSLMODE_FROM_TARGET=require`.

**The master password is managed by RDS.** It is created, stored and rotated in
Secrets Manager. The application password is a write-only Terraform argument.
Neither is in the state file. The temporary replication password is stored inside
PostgreSQL's subscription, so `05_finalize.sh` deletes that role.

**AWS-managed keys.** A customer-managed key costs $1 a month and takes at least
7 days to delete. Use one when you need to control or share access to the key.

**One Terraform stack without modules.** There is one environment and nothing is
reused. The budget and state bucket are separate, because they exist before
the database and outlive it.

**RDS, not PostgreSQL on EC2.** RDS handles backups, patching and failover. The
limits: no superuser, no server access, only supported extensions. The local target
has the same limits, so the tests would catch code that needs a superuser.

**Multi-AZ is not a read replica.** Multi-AZ is a synchronous standby for
availability, and cannot be read. A read replica is asynchronous and is for
reading. This project turns Multi-AZ on only for the failover test.

## Change for real production

Multi-AZ on; `skip_final_snapshot = false` and `delete_automated_backups = false`;
longer backup and log retention; flow logs; a larger instance class; a VPN in
place of the relay. `.checkov.yaml` lists every security finding accepted here, with
the reason.
