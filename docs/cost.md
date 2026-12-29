# Cost

Mumbai (`ap-south-1`), on-demand, USD before tax. Prices are from the public AWS
price list on 28 December 2026, except the relay disk, which is an estimate.
Check them again before you start: <https://calculator.aws>.

| Item | Price | Per hour | Month (730 h) |
|---|---|---|---|
| RDS db.t4g.micro, Single-AZ | $0.021 / h | 0.0210 | 15.33 |
| RDS storage, 20 GB gp3 | $0.131 / GB-month | 0.0036 | 2.62 |
| Relay t4g.nano | $0.0028 / h | 0.0028 | 2.04 |
| Relay public IPv4 address | $0.005 / h | 0.0050 | 3.65 |
| Relay disk, 8 GB gp3 | about $0.09 / GB-month | 0.0010 | 0.73 |
| Secrets Manager, 2 secrets | $0.40 each / month | 0.0011 | 0.80 |
| **Total** | | **0.035** | **25.17** |
| With Multi-AZ (instance and storage double) | | 0.059 | 43.12 |

Expected to be free at this size: backups up to the size of the database storage,
6 CloudWatch alarms (the free tier has 10), 7 days of Performance Insights, and
AWS-managed keys. Logs and the state bucket should cost cents.

**The whole project in one day:** 8 hours is about $0.30. The restore drill and one
hour of Multi-AZ add about $0.05. Leaving it on by accident is the real risk, at
about $0.83 a day.

**Suggested limit:** a $10 budget. The first alert then comes at $5, about six days
of forgetting to run `teardown.sh`.

What keeps it cheap: no NAT gateway, Multi-AZ off by default, storage growth
stopped at 50 GB, and no paid CPU bursts on the relay. RDS T4g instances **do**
bill extra CPU when it stays high for a long time; the CPU alarm warns about that.
