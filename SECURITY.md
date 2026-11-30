# Securing mikesambou.com

How the site is hosted today, what's wrong with it, and what to change — in priority order. Item 4 is implemented in code (it needs a one-time setup); the rest is a checklist.

## Current setup

- `iac/main.tf`: one S3 bucket with `acl = "public-read"` and static website hosting, served over **HTTP** at http://mikesambou.com.
- `.github/workflows/main.yml`: deploys `public/` on push to `main` using GitHub OIDC (see item 4). Previously it used long-lived access keys and also deployed on every pull request.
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

## 4. Fix the deploy pipeline — ✅ done in code, needs one-time setup

`.github/workflows/main.yml` and `iac/github-oidc/main.tf` now:

- Deploy only on `push` to `main` and manual runs. **Pull requests no longer deploy.**
- Authenticate with **GitHub OIDC** instead of long-lived access keys. The role trusts only `repo:msambou/cloud-resume-challenge:environment:production`.
- Use a **least-privilege** role: `s3:ListBucket` on the bucket, `s3:PutObject`/`s3:DeleteObject` on its objects, and `cloudfront:CreateInvalidation` only if you set a distribution.
- Replace the third-party deploy action with `aws s3 sync --delete`. The CloudFront invalidation step runs only when `CF_DISTRIBUTION_ID` is set.
- Pin actions to commit SHAs (`actions/checkout` v7.0.1, `aws-actions/configure-aws-credentials` v6.3.1), use minimal `permissions`, and run the job in a `production` environment with no concurrent deploys.

### One-time setup (in this order)

1. **Create the role:**

   ```bash
   cd iac/github-oidc && terraform init && terraform apply
   ```

   This folder only creates IAM resources and never touches the bucket. Keep the `terraform.tfstate` it writes (it's gitignored), or add a remote backend (item 6).

   If your account already has a GitHub OIDC provider, pass its ARN: `-var github_oidc_provider_arn=arn:aws:iam::<account>:oidc-provider/token.actions.githubusercontent.com`.
2. **Add the secret.** In GitHub, go to Settings → Secrets and variables → Actions and add `AWS_DEPLOY_ROLE_ARN` with the `deploy_role_arn` output. `S3_BUCKET` and `S3_BUCKET_REGION` stay as they are.
3. **Lock the environment.** Under Settings → Environments → `production`, set deployment branches to `main` only. The environment is created automatically on the first run if it doesn't exist yet.
4. **Test it.** Run the workflow manually (Actions → Deploy site to AWS S3 → Run workflow) and confirm it succeeds.
5. **Remove the old keys.** Delete the `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` secrets, then deactivate and delete that IAM user's access keys in AWS.

Until steps 1–2 are done, deploys will fail at "Configure AWS credentials". That failure is safe: nothing is published.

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
