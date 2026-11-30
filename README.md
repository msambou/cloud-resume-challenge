# mikesambou.com

Personal site of Michael Sambou — Platform Engineer (Kubernetes, AI infrastructure).

- `public/` — the site: one static `index.html`, one stylesheet, and a small script for the view counter. No build step, no dependencies.
- `iac/` — original Terraform for the S3 bucket. **Out of date; don't apply it.** The state was lost, and AWS resources are now managed in the console (see SECURITY.md, item 6).
- `.github/workflows/main.yml` — deploys `public/` to S3 on push to `main`, signing in to AWS with GitHub OIDC.

Preview locally:

```bash
python3 -m http.server -d public 8000
```

See [SECURITY.md](SECURITY.md) for how the hosting is secured: status of each item, the console runbook for HTTPS via CloudFront, the OIDC deploy setup, and what's left.
