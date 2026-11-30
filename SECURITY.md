# Securing mikesambou.com

How the site is hosted today, what's wrong with it, and what to change — in priority order. Nothing here has been applied yet; it's a checklist.

## Current setup

- `iac/main.tf`: one S3 bucket with `acl = "public-read"` and static website hosting, served over **HTTP** at http://mikesambou.com.
- `.github/workflows/main.yml`: deploys `public/` with long-lived AWS access keys stored in GitHub secrets, via a third-party action, on **every push and every pull request** to `main`.
- View counter: API Gateway (`dev` stage) + Lambda (code lives in another repo), called with `GET` and `PUT` from the browser.

## 1. Serve over HTTPS with CloudFront (highest priority)

S3 website endpoints only speak HTTP, so the site has no TLS. Browsers mark it "Not secure", which recruiters notice.

- Request an **ACM certificate in `us-east-1`** for `mikesambou.com` and `www.mikesambou.com` (DNS validation).
- Create a **CloudFront distribution** with the bucket as origin, `viewer_protocol_policy = "redirect-to-https"`, `default_root_object = "index.html"`, TLS 1.2+ (`TLSv1.2_2021`), HTTP/2 and HTTP/3.
- Point Route 53 `A`/`AAAA` **alias records** for the apex and `www` at the distribution.

## 2. Make the bucket private

- Remove `acl = "public-read"` and website hosting from the bucket.
- Turn on **S3 Block Public Access** (all four settings) and set object ownership to `BucketOwnerEnforced` (disables ACLs).
- Give CloudFront access with **Origin Access Control (OAC)** and a bucket policy that only allows `s3:GetObject` when `AWS:SourceArn` is your distribution.
- Enable default encryption (SSE-S3) and **versioning** so a bad deploy can be rolled back.
- Drop the `cors_rule` — a static site doesn't need `PUT`/`POST` from `*`.

## 3. Add security headers

Attach a CloudFront **response headers policy**:

| Header | Value |
| --- | --- |
| `Strict-Transport-Security` | `max-age=31536000; includeSubDomains; preload` |
| `Content-Security-Policy` | `default-src 'self'; img-src 'self'; style-src 'self'; script-src 'self'; connect-src https://tjxx0uyvij.execute-api.us-east-2.amazonaws.com; frame-ancestors 'none'; base-uri 'self'; form-action 'none'` |
| `X-Content-Type-Options` | `nosniff` |
| `Referrer-Policy` | `strict-origin-when-cross-origin` |
| `Permissions-Policy` | `camera=(), microphone=(), geolocation=()` |

The redesigned page loads no third-party scripts, fonts or CSS, so this strict CSP works as-is. Check with https://securityheaders.com after deploying.

## 4. Fix the deploy pipeline

- **Stop deploying on `pull_request`.** Right now opening a PR against `main` publishes it to production. Trigger only on `push` to `main` (and `workflow_dispatch`).
- **Replace access keys with GitHub OIDC.** Create an IAM OIDC provider for `token.actions.githubusercontent.com` and a role whose trust policy only allows `repo:msambou/cloud-resume-challenge:ref:refs/heads/main`. Then delete the IAM user's access keys and the `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` secrets.
- **Least privilege** for that role: `s3:ListBucket` on the bucket, `s3:PutObject`/`s3:DeleteObject` on `bucket/*`, and `cloudfront:CreateInvalidation` on the distribution.
- **Drop the third-party deploy action.** Use `aws-actions/configure-aws-credentials` (with `role-to-assume`) and plain `aws s3 sync public/ s3://BUCKET --delete`, then `aws cloudfront create-invalidation --paths "/*"`.
- Pin actions to a commit SHA, upgrade `actions/checkout` to v4+, set `permissions: { id-token: write, contents: read }`, and add a GitHub **environment** with protection rules for production.

Sketch:

```yaml
on:
  push:
    branches: [main]
  workflow_dispatch:

permissions:
  id-token: write
  contents: read

jobs:
  deploy:
    runs-on: ubuntu-latest
    environment: production
    steps:
      - uses: actions/checkout@<sha>
      - uses: aws-actions/configure-aws-credentials@<sha>
        with:
          role-to-assume: ${{ vars.DEPLOY_ROLE_ARN }}
          aws-region: us-east-2
      - run: aws s3 sync public/ s3://${{ vars.S3_BUCKET }} --delete
      - run: aws cloudfront create-invalidation --distribution-id ${{ vars.CF_DISTRIBUTION_ID }} --paths "/*"
```

## 5. Harden the view-counter API

- **CORS:** allow only `https://mikesambou.com` (and `www`), not `*`.
- **One endpoint:** replace `GET` + `PUT` with a single `POST /views` that atomically increments (`UpdateItem` with `ADD`) and returns the new count. One request per visit, no public write-without-read.
- **Throttling:** set API Gateway stage throttling (e.g. rate 5 rps, burst 10) or a **WAF rate-based rule**, so a script can't inflate the count or run up your bill.
- **Stage:** move from `dev` to a `prod` stage, ideally behind a custom domain such as `api.mikesambou.com`.
- **Lambda role:** only `dynamodb:UpdateItem`/`GetItem` on the one table; set reserved concurrency (e.g. 5) as a cost cap.
- Optionally route `/api/*` through the same CloudFront distribution so the browser never calls a raw `execute-api` URL.

## 6. Terraform hygiene

- The inline `acl`, `website` and `cors_rule` blocks on `aws_s3_bucket` are deprecated in AWS provider v4+. Use `aws_s3_bucket_public_access_block`, `aws_s3_bucket_ownership_controls`, `aws_s3_bucket_versioning`, `aws_s3_bucket_server_side_encryption_configuration`, `aws_s3_bucket_policy`, `aws_cloudfront_origin_access_control`, `aws_cloudfront_distribution`, `aws_acm_certificate`, `aws_route53_record`.
- Use **remote state** (S3 backend with locking) instead of local state.
- Remove the hard-coded `profile` from the provider; pass it with `AWS_PROFILE` locally.
- Keep the counter's Lambda/API/DynamoDB in Terraform too, so everything is reproducible.

## 7. AWS account basics

- MFA on the root user; no root access keys.
- Use IAM Identity Center (SSO) for your own access instead of IAM user keys.
- CloudTrail enabled in all regions.
- An AWS Budgets alert (e.g. $5/month) so abuse of the counter or CloudFront shows up quickly.
- Optional: DNSSEC signing on the Route 53 hosted zone; CAA record restricting issuers to Amazon.

## Already addressed by the redesign

- No third-party JavaScript (removed jQuery, an outdated mustache.js 0.7.2 from a CDN, GitHub widgets and an RSS reader).
- No personal phone number on the page.
- Removed a `<script>` tag that loaded the counter API's JSON response as executable script.
