# MyApp

This project was generated using [Angular CLI](https://github.com/angular/angular-cli) version 21.2.8.

## Live demo

The production build is hosted as a static site behind CloudFront. See
[`infra/static-site.yaml`](infra/static-site.yaml) and
[`scripts/deploy-static-site.sh`](scripts/deploy-static-site.sh) for the stack
and deployment tooling, and the "Static site deployment" section below for
usage, update and rollback instructions.

## Development server

To start a local development server, run:

```bash
ng serve
```

Once the server is running, open your browser and navigate to `http://localhost:4200/`. The application will automatically reload whenever you modify any of the source files.

## Code scaffolding

Angular CLI includes powerful code scaffolding tools. To generate a new component, run:

```bash
ng generate component component-name
```

For a complete list of available schematics (such as `components`, `directives`, or `pipes`), run:

```bash
ng generate --help
```

## Building

To build the project run:

```bash
ng build
```

This will compile your project and store the build artifacts in the `dist/` directory. By default, the production build optimizes your application for performance and speed.

## Running unit tests

To execute unit tests with the [Vitest](https://vitest.dev/) test runner, use the following command:

```bash
ng test
```

## Running end-to-end tests

For end-to-end (e2e) testing, run:

```bash
ng e2e
```

Angular CLI does not come with an end-to-end testing framework by default. You can choose one that suits your needs.

## Static site deployment

The production build (`dist/my-app/browser`) is hosted as a static demo site:
one CloudFormation stack (`infra/static-site.yaml`) owns a private S3 bucket,
a CloudFront distribution and its Origin Access Control (OAC). The bucket
blocks all public access; only the exact CloudFront distribution can read
objects, via an OAC bucket-policy condition on that distribution's ARN.
HTTP requests redirect to HTTPS. `index.html` is served with `no-cache` so a
new deploy is picked up immediately; hashed JS/CSS bundles are served with a
one-year immutable cache. A client-side route refresh (e.g. `/some/path`)
would otherwise hit a private-bucket `403`; CloudFront's custom error
responses map `403`/`404` to `/index.html` with a `200`, so the Angular app
shell still loads and the router takes over. (The generated app currently
defines no routes, so this is exercised as the configured SPA fallback rather
than against a real in-app route.)

All commands run against the Product's shared **Ignacio-dev** AWS
connection and must go through `adp-cred`, never ambient/local credentials:

```bash
adp-cred assume --service aws --label Ignacio-dev --exec bash scripts/deploy-static-site.sh deploy
```

`deploy` runs `npm ci` + `ng test` + `ng build --configuration production`,
applies the CloudFormation stack (create if missing, update if changed),
syncs the build output to S3, and invalidates the CloudFront cache. Each
stage can also be run on its own (`build`, `stack`, `upload`) — see the
script header for details and env overrides (`STACK_NAME`, `APP_NAME`,
`AWS_REGION`).

Other useful commands (all via the same `adp-cred assume ... --exec`
wrapper):

```bash
bash scripts/deploy-static-site.sh url      # print the live HTTPS URL
bash scripts/deploy-static-site.sh status   # stack status + outputs
bash scripts/deploy-static-site.sh cleanup  # empty the bucket and delete the stack (destructive)
```

**Update**: re-run `deploy` (or just `build` + `upload` if the infra hasn't
changed) — it is safe to re-run; `aws cloudformation deploy` only applies a
diff and the S3 sync removes files that no longer exist in the new build.

**Rollback**: there is no built-in version history; to roll back, check out
the previous commit and re-run `deploy` (or `build` + `upload`) from it.

**Recovery from a failed/partial apply**: the `stack` step detects a stack
stuck in `ROLLBACK_COMPLETE` or `DELETE_FAILED` and deletes it before
re-applying, so retries don't create a duplicate stack or distribution.

**Cleanup**: `bash scripts/deploy-static-site.sh cleanup` (via `adp-cred`)
empties the S3 bucket and deletes the stack (bucket, bucket policy,
CloudFront distribution and OAC). This is not run automatically — the stack
is left running for review.

## Additional Resources

For more information on using the Angular CLI, including detailed command references, visit the [Angular CLI Overview and Command Reference](https://angular.dev/tools/cli) page.
