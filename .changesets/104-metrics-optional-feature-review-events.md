---
type: fixed
bump: patch
---
**`/review-loop` and `/autofix` metrics are recorded on PRs with no spec.** `review_iteration`, `autofix_applied` and `stall` now take an optional `feature`. Before, `hs-metric` rejected these events without one, so a run on a spec-less PR was either lost or tagged with an invented feature id. Feature-less rows still count toward review-loop cost. They stay out of feature throughput: `report.py` counts `features`, `live` and iterations-to-converge only from rows that carry a feature. A backfilled row must still carry one.
