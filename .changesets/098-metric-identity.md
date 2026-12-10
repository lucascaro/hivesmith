---
type: fixed
bump: patch
pr: 109
---
- `hs-metric` now records the repository's name as `project` when run from a linked worktree, instead of the worktree folder's name, and fills `session_id` from Claude Code's `CLAUDE_CODE_SESSION_ID`. Events from parallel workers no longer scatter across one project name per worktree.
