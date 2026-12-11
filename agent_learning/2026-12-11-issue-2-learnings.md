# Issue #2 — Deploy sample-angular-app to S3/CloudFront — learnings

## Outcome
Deployed and live-verified. Stack `sample-angular-app-site` in account
`264144530906` (`us-east-1`), via the `Ignacio-dev` AWS connection.
Live URL: `https://d2627sfgfea9fe.cloudfront.net` (distribution
`E2S0ABUN97LUK9`, bucket `sample-angular-app-site-264144530906-us-east-1`).
Source commit: `d38ec2aee568be876dd2bfb2c7662a0e6ce7b2d8` (HEAD~1 on
`agent/issue-2` at the time of this run). PR: #3.

## What worked
- `adp-cred assume --service aws --label Ignacio-dev --exec <cmd> <args...>`
  — note `--exec` takes `CMD [ARGS...]` as **separate argv entries**, not one
  quoted shell string. `--exec aws sts get-caller-identity` works;
  `--exec "aws sts get-caller-identity"` fails with
  `FileNotFoundError: [Errno 2] No such file or directory: b'/bin/aws sts get-caller-identity'`
  because it tries to exec the whole string as a single binary path. To run a
  shell script or compound command, use `--exec bash scripts/foo.sh args` or
  `--exec sh -c '...'`.
- Standard OAC pattern (S3 bucket + `AWS::CloudFront::OriginAccessControl` +
  `AWS::CloudFront::Distribution` with `OriginAccessControlId` +
  `AWS::S3::BucketPolicy` conditioned on `AWS:SourceArn` =
  `arn:aws:cloudfront::<account>:distribution/<id>`) applies cleanly in one
  `aws cloudformation deploy` — no manual two-step needed, CFN resolves the
  bucket→distribution→bucket-policy dependency chain fine via `!GetAtt`/`!Ref`
  even though policy references the distribution's `Id`.
- Used the AWS-managed cache policies instead of custom ones to keep the
  template short: `658327ea-f89d-4fab-a63d-7e88639e58f6` (CachingOptimized,
  used as `DefaultCacheBehavior` for hashed JS/CSS) and
  `4135ea2d-6df8-44a3-9df3-4b5a84be39ad` (CachingDisabled, used as a
  `CacheBehaviors` entry for `index.html` specifically) plus matching S3
  `Cache-Control` headers set at upload time (`public,max-age=31536000,immutable`
  for hashed assets via `aws s3 sync --exclude index.html`, `no-cache` for
  `index.html` via a separate `aws s3 cp`).
- No ACM certificate / custom domain was needed — using the default
  `*.cloudfront.net` domain with `CloudFrontDefaultCertificate: true` avoids
  the whole DNS-validation dance and matches the issue's scope ("No custom
  domain... required. Use the CloudFront hostname and certificate.").
- A private, OAC-fronted bucket returns **403**, not 404, for a missing key
  (because `ListBucket` is also denied — no "NoSuchKey" disambiguation is
  possible). The SPA-fallback `CustomErrorResponses` must map **both** 403
  and 404 to `/index.html` with response code 200, or route refreshes break.

## Gotcha: `NODE_ENV=production` silently breaks `npm ci`
The task's shell environment had `NODE_ENV=production` set globally (not an
explicit `NPM_CONFIG_OMIT` env var — `npm config get omit` showed `["dev"]`
coming from that `NODE_ENV`). Plain `npm ci` then installed only
`dependencies` (4 packages: `@angular/common` et al.) and silently skipped
`devDependencies`, which hold `@angular/cli`/`@angular/build`/`vitest` — i.e.
the entire build toolchain. The failure mode isn't an error on `npm ci`
itself; `ng build`/`ng test` just aren't resolvable afterward. Fix: run the
install (and build/test) with `NODE_ENV=development npm ci --include=dev`.
This is now baked into `scripts/deploy-static-site.sh` and called out with a
comment — a future agent re-running `npm ci` bare in a similar sandboxed
shell will hit the exact same trap.

## Gotcha: pre-existing busy AWS account
`aws cloudformation list-stacks` in this account returned ~60 unrelated
stacks (Amplify apps for other demos, `staticdemo-website` in
`DELETE_FAILED`, etc.) — this is a shared multi-tenant demo account, not a
clean sandbox. Confirmed none of those matched this app before creating
anything, and gave the new stack an unambiguous, app-specific name
(`sample-angular-app-site`) plus an `app` tag so it's identifiable and
doesn't collide with or get confused for other tenants' resources.

## Verification gaps (disclosed in the PR, not silently dropped)
- No headless-browser screenshot was taken — verification is `curl`/HTTP-level
  (status codes, content-type, actual returned HTML/JS/CSS bytes), not a
  rendered-browser check. No browser-automation tool was available/invoked in
  this run.
- Plain `http://` → `https://` redirect is configured
  (`ViewerProtocolPolicy: redirect-to-https`) but a live `curl http://...`
  check timed out — this sandbox's outbound network appears to block port 80
  entirely (`curl: (28) ... Could not connect to server` after ~137s), not a
  CloudFront behavior issue. Treat this as unverified-from-this-sandbox, not
  as a failure of the redirect config.
- The generated Angular app ships with an empty `app.routes.ts` (no real
  routes), so the "client-side route refresh" check (AC-04) exercised the
  CloudFront SPA-fallback behavior against an arbitrary nonexistent path
  (`/some/client/route`, `/does/not/exist/at/all`) rather than a real in-app
  route — both returned 200 with HTML byte-identical to `/`. This matches the
  issue's explicit fallback instruction for when no non-root route exists.

## Reusable commands for the next agent
```bash
# Everything below must go through the Ignacio-dev connection, never ambient creds.
adp-cred assume --service aws --label Ignacio-dev --exec aws sts get-caller-identity
adp-cred assume --service aws --label Ignacio-dev --exec bash scripts/deploy-static-site.sh deploy
adp-cred assume --service aws --label Ignacio-dev --exec bash scripts/deploy-static-site.sh status
adp-cred assume --service aws --label Ignacio-dev --exec bash scripts/deploy-static-site.sh cleanup   # destructive
```
