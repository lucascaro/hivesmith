---
type: changed
bump: minor
pr: 109
---
- Decision records are accepted in chat: when an agent proposes a record and you are in the session, it asks once (**Accept** / **Leave proposed**) and runs `hs-decision accept` for you on **Accept**. Parked or unattended workers leave the record proposed; `/coordinator` offers it to you later.
