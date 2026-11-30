# Securing mikesambou.com

How the site is hosted, what has been hardened, and what's left. The AWS resources are managed in the **AWS console**. The original Terraform state was lost, so `iac/` no longer matches what's deployed (see item 6).

## Status

| # | Item | Status |
| --- | --- | --- |
| 1 | HTTPS via CloudFront + ACM | ✅ Done: apex and `www` on CloudFront, ACM cert valid to Jun 2027 (auto-renews) |
| 2 | Private bucket (Origin Access Control) | In progress: OAC works; still to do: [step 6](#step-6-lock-the-bucket-down-only-after-step-5-works) (remove public access, disable website hosting) |
| 3 | Security headers | ✅ Done with the managed `SecurityHeadersPolicy`; CSP not yet added (see step 2) |
| 4 | Deploy pipeline (OIDC, no PR deploys) | ✅ Done |
| 5 | Harden the view-counter API | To do |
| 6 | Infrastructure as code | Deferred |
| 7 | AWS account basics | Partly done (admin user + MFA) |

## Current setup

- **DNS:** Route 53 hosted zone `mikesambou.com`.
- **Hosting:** CloudFront distribution `d2l4hjb1d43im9.cloudfront.net` serves `mikesambou.com` and `www.mikesambou.com` over HTTPS from the S3 bucket `mikesambou.com` (us-east-2) via Origin Access Control. Until step 6 is done, the bucket's old S3 website address is still public, and the unused `www.mikesambou.com` redirect bucket still exists.
- **Deploys:** `.github/workflows/main.yml` syncs `public/` to the bucket on push to `main`, using GitHub OIDC (item 4).
- **View counter:** API Gateway (`dev` stage) + Lambda (code in another repo), called with `GET` and `PUT` from the browser.

---

## 1–3. HTTPS, private bucket and security headers

Put CloudFront in front of the bucket with a free ACM certificate, then make the bucket private. The site stays up throughout: DNS switches only after CloudFront works, and the bucket is locked only after that. Cost at this traffic is $0 (ACM is free, CloudFront's free tier covers 1 TB a month, and Route 53 alias queries are free).

### Step 1: Certificate (must be in us-east-1)

1. Switch the console region to **US East (N. Virginia)**. Go to **Certificate Manager → Request → Request a public certificate**.
2. Domain names: `mikesambou.com` and `www.mikesambou.com`. Choose **DNS validation** and **RSA 2048**, then click **Request**.
3. Open the certificate and click **Create records in Route 53 → Create records**.
4. Wait for the status **Issued** (usually 2–10 minutes).

### Step 2: Security headers policy

> **On the CloudFront Free plan**, custom response headers policies aren't available. Choose the managed **`SecurityHeadersPolicy`** on the default behavior instead (this is what's in use). It sets HSTS (`max-age=31536000`), `X-Content-Type-Options`, `X-Frame-Options: SAMEORIGIN`, `Referrer-Policy` and `X-XSS-Protection`, but no Content-Security-Policy. Add the CSP as a `<meta http-equiv="Content-Security-Policy">` tag in `index.html` instead. A meta tag can't set `frame-ancestors`, but `X-Frame-Options` covers that. The custom policy below applies only on paid plans.

Go to **CloudFront → Policies → Response headers → Create response headers policy**, name it `mikesambou-security-headers`, and turn on each of these with **Origin override** ticked:

| Header | Value |
| --- | --- |
| `Strict-Transport-Security` | max-age `31536000`, includeSubDomains (leave preload off for now) |
| `X-Content-Type-Options` | `nosniff` |
| `X-Frame-Options` | `DENY` |
| `Referrer-Policy` | `strict-origin-when-cross-origin` |
| `Content-Security-Policy` | `default-src 'self'; img-src 'self'; style-src 'self'; script-src 'self'; connect-src https://tjxx0uyvij.execute-api.us-east-2.amazonaws.com; frame-ancestors 'none'; base-uri 'self'; form-action 'none'` |

The page loads no third-party scripts, fonts or CSS, so this strict CSP works as-is. If the counter API URL changes, update `connect-src`.

### Step 3: CloudFront distribution

Go to **CloudFront → Distributions → Create distribution**. If it offers a pricing plan, **Free** is fine; otherwise choose pay-as-you-go.

- **Origin domain:** `mikesambou.com.s3.us-east-2.amazonaws.com`. Use the regular bucket address, not the `s3-website` one.
- **Origin access:** choose **Origin access control settings → Create new OAC** and keep the defaults (sign requests).
- **Viewer protocol policy:** Redirect HTTP to HTTPS.
- **Allowed HTTP methods:** GET, HEAD.
- **Cache policy:** CachingOptimized.
- **Response headers policy:** `mikesambou-security-headers`.
- **WAF:** "Do not enable security protections", unless your plan includes it at no cost.
- **Alternate domain names:** `mikesambou.com`, `www.mikesambou.com`.
- **Custom SSL certificate:** the one from step 1. **Security policy:** TLSv1.2_2021.
- **HTTP versions:** HTTP/2 and HTTP/3. **Default root object:** `index.html`. **IPv6:** on.

After you create it, note the **distribution ID** and the **`dxxxx.cloudfront.net`** domain. When the banner says the bucket policy needs updating, click **Copy policy**.

### Step 4: Let CloudFront read the bucket (keep public access for now)

1. Go to **S3 → mikesambou.com → Permissions → Bucket policy → Edit**. Add the copied statement to the `Statement` array **next to** the existing public-read statement, then save.
2. Open `https://dxxxx.cloudfront.net`. The site should load with a padlock and the view counter should show a number.

### Step 5: Point the domain at CloudFront

1. In **Route 53 → Hosted zones → mikesambou.com**:
   - Edit the **A** record for `mikesambou.com` to be an **Alias to CloudFront distribution**, and pick yours.
   - Create an **AAAA** record for `mikesambou.com` with the same alias.
   - Do the same (A and AAAA) for `www.mikesambou.com`.
2. After about 5 minutes:

   ```bash
   curl -sI https://mikesambou.com | head -12
   ```

   Expect `HTTP/2 200` and a `strict-transport-security` header. `http://` should redirect to `https://`.

### Step 6: Lock the bucket down (only after step 5 works)

1. **S3 → mikesambou.com → Permissions:**
   - **Bucket policy:** delete the public-read statement and keep only the CloudFront one.
   - **Block public access:** tick **Block all public access**.
   - **Object Ownership:** choose **ACLs disabled (Bucket owner enforced)**.
2. **Properties → Static website hosting → Disable.**
3. **Properties:** confirm default encryption is SSE-S3. Turn on **Bucket Versioning** so a bad deploy can be rolled back.
4. Reload `https://mikesambou.com` to confirm.
5. Delete the `www.mikesambou.com` redirect bucket; `www` is served by CloudFront now.

### Step 7: Invalidate the cache on deploy

1. In **IAM → Roles → github-deploy-mikesambou-site → `deploy-site` policy → Edit**, add:

   ```json
   {
     "Sid": "InvalidateCache",
     "Effect": "Allow",
     "Action": "cloudfront:CreateInvalidation",
     "Resource": "arn:aws:cloudfront::<ACCOUNT_ID>:distribution/<DISTRIBUTION_ID>"
   }
   ```

2. In **GitHub → Settings → Secrets and variables → Actions → Variables**, add `CF_DISTRIBUTION_ID` set to the distribution ID. The workflow's invalidation step runs only when this variable is set.

### Step 8: Check

- Run the domain through https://securityheaders.com and aim for an A.
- If the view counter disappears, the counter API's CORS setting is rejecting the new origin. Allow `https://mikesambou.com` in API Gateway.
- Optional, once HTTPS is permanent:
  - turn on HSTS **preload** and submit the domain at https://hstspreload.org
  - add a Route 53 **CAA** record `0 issue "amazon.com"`

---

## 4. Deploy pipeline ✅

`.github/workflows/main.yml`:

- Deploys only on `push` to `main` and manual runs. Pull requests never deploy.
- Signs in to AWS with **GitHub OIDC**; there are no long-lived access keys.
- Uses `aws s3 sync --delete`, plus a CloudFront invalidation when `CF_DISTRIBUTION_ID` is set.
- Pins actions to commit SHAs (`actions/checkout` v7.0.1, `aws-actions/configure-aws-credentials` v6.3.1), uses minimal `permissions`, and runs in the `production` environment with no concurrent deploys.

### How it's set up in AWS (console)

- **Identity provider:** IAM → Identity providers → OpenID Connect `token.actions.githubusercontent.com`, audience `sts.amazonaws.com`.
- **Role:** `github-deploy-mikesambou-site`. Its trust policy allows only this repo's `production` environment:

  ```json
  {
    "Version": "2012-10-17",
    "Statement": [
      {
        "Effect": "Allow",
        "Principal": {
          "Federated": "arn:aws:iam::<ACCOUNT_ID>:oidc-provider/token.actions.githubusercontent.com"
        },
        "Action": "sts:AssumeRoleWithWebIdentity",
        "Condition": {
          "StringEquals": {
            "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
            "token.actions.githubusercontent.com:sub": "repo:msambou/cloud-resume-challenge:environment:production"
          }
        }
      }
    ]
  }
  ```

- **Inline policy `deploy-site`:** `s3:ListBucket` on `arn:aws:s3:::mikesambou.com` and `s3:PutObject`/`s3:DeleteObject` on `arn:aws:s3:::mikesambou.com/*`. Add the CloudFront statement from step 7 of the runbook above.
- **GitHub:**
  - secrets `AWS_DEPLOY_ROLE_ARN`, `S3_BUCKET`, `S3_BUCKET_REGION`
  - optional variable `CF_DISTRIBUTION_ID`
  - environment `production`, restricted to `main`

### Troubleshooting

- `Not authorized to perform sts:AssumeRoleWithWebIdentity`: the trust policy doesn't match. Check the account ID, the repo name, and that the environment is named exactly `production`.
- `AccessDenied` during sync: the bucket name in `deploy-site` is wrong.

### Cleanup checklist

- [ ] Delete the `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` GitHub secrets.
- [ ] Deactivate, then delete, the old deploy user's access keys (and the user, if it exists only for deploys).
- [ ] Make sure `AdministratorAccess` is attached only to the `admin` group.

## 5. Harden the view-counter API

- **CORS:** allow only `https://mikesambou.com` (and `https://www.mikesambou.com`), not `*`.
- **One endpoint:** replace `GET` + `PUT` with a single `POST /views` that atomically increments (DynamoDB `UpdateItem` with `ADD`) and returns the new count.
- **Throttling:** set API Gateway stage throttling (e.g. 5 rps, burst 10) so a script can't inflate the count or run up the bill.
- **Stage:** move from `dev` to `prod`, ideally behind a custom domain such as `api.mikesambou.com`.
- **Lambda:** grant only `dynamodb:UpdateItem`/`GetItem` on the one table; set reserved concurrency (e.g. 5) as a cost cap.

## 6. Infrastructure as code (deferred)

The Terraform state for `iac/main.tf` was stored on a machine that's no longer available. That file describes the original public bucket and **does not match** what's deployed. **Don't run `terraform apply` in `iac/`**: it would try to recreate the bucket and revert the hardening.

To bring IaC back later:

- Start a fresh configuration with a **remote S3 backend** (with state locking), so state can't be lost again.
- Adopt the existing resources with Terraform `import` blocks:
  - the bucket and its policy
  - the CloudFront distribution, OAC and headers policy
  - the ACM certificate
  - the Route 53 records
  - the OIDC provider and deploy role
  - the counter's API, Lambda and DynamoDB table
- Use the split S3 resources (`aws_s3_bucket_policy`, `aws_s3_bucket_public_access_block`, and so on) rather than the deprecated inline `acl`/`website`/`cors_rule` blocks.

## 7. AWS account basics

- [x] Admin user in an `admin` group with `AdministratorAccess`.
- [ ] MFA on the admin user and on root; no root access keys.
- [ ] CloudTrail enabled in all regions.
- [ ] AWS Budgets alert (e.g. $5/month).
- [ ] Optional: IAM Identity Center instead of an IAM user, and DNSSEC on the Route 53 zone.

## Already addressed by the redesign

- No third-party JavaScript (removed jQuery, an outdated mustache.js 0.7.2 from a CDN, GitHub widgets and an RSS reader).
- No personal phone number on the page.
- Removed a `<script>` tag that loaded the counter API's JSON response as executable script.
