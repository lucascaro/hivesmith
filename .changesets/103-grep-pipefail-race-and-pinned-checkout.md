---
type: fixed
bump: patch
---
Fixed a pipefail race in `grep -q` checks across shipped scripts (feature ingest, branch-sweep, namecheck, plan-html stop, installer cron detection, pre-push hooks): `grep -q` exits on its first match, the producer can die of SIGPIPE, and `pipefail` then reports the match as a failure. Checks now read from here-strings or process substitution. The scaffolded `changesets.yml` workflow pins `actions/checkout` to a commit SHA.
