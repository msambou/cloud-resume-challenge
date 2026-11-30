# mikesambou.com

Personal site of Michael Sambou — Platform Engineer (Kubernetes, AI infrastructure).

- `public/` — the site: one static `index.html`, one stylesheet, and a small script for the view counter. No build step, no dependencies.
- `iac/` — Terraform for the S3 bucket.
- `.github/workflows/main.yml` — deploys `public/` to S3 on push to `main`.

Preview locally:

```bash
python3 -m http.server -d public 8000
```

See [SECURITY.md](SECURITY.md) for the hosting security checklist (HTTPS via CloudFront, private bucket, OIDC deploys, counter API hardening).
