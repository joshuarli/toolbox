Prefix: TOOL
Next: 16

# Backlog: tool

### TOOL-15 · P1 · CI cannot check out private shadowdriver

- **Area:** Build
- **Where:** `.github/workflows/ci.yml`, `.github/workflows/lint.yml`, the `shadowdriver` path dependency
- **Problem:** Default-branch CI and lint fail because `actions/checkout` of `joshuarli/shadowdriver` returns 404. That repository is private, so the workflow token cannot see it, and lint then fails because the path dependency is absent. Runs: [42509075952](https://github.com/joshuarli/toolbox/actions/runs/42509075952) and [42509075997](https://github.com/joshuarli/toolbox/actions/runs/42509075997). Unblocks when the workflow can read that private repository, or when toolbox no longer needs a checkout of it.
- **Recommendation:** Give the checkout a credential that can read `joshuarli/shadowdriver`, or stop the public build from requiring that private tree. Do not copy the private tree into this repository.
- **Fix with:** upgrade-the-world
- **Effort:** S

