#!/usr/bin/env bash
# Idempotent build + deploy for the sample-angular-app static demo site.
#
# Resources: one CloudFormation stack (infra/static-site.yaml) owning a
# private S3 bucket + CloudFront distribution + origin access control.
# Safe to re-run: `aws cloudformation deploy` only applies a diff, the S3
# sync is a delete-reconciling mirror, and CloudFront invalidation is
# idempotent (a new one simply supersedes the old cached copies).
#
# Run this through the Product's AWS connection, e.g.:
#   adp-cred assume --service aws --label Ignacio-dev --exec scripts/deploy-static-site.sh deploy
#
# Usage:
#   scripts/deploy-static-site.sh build      # npm ci + test + production build only
#   scripts/deploy-static-site.sh stack      # create/update the CloudFormation stack only
#   scripts/deploy-static-site.sh upload     # sync dist/ to S3 + invalidate CloudFront (stack must exist)
#   scripts/deploy-static-site.sh deploy     # build + stack + upload (default)
#   scripts/deploy-static-site.sh url        # print the live site URL
#   scripts/deploy-static-site.sh status     # print stack status and outputs
#   scripts/deploy-static-site.sh cleanup    # delete the stack (S3 objects first) -- destructive, not run automatically
#
# Env overrides: AWS_REGION (default us-east-1), STACK_NAME (default
# sample-angular-app-site), APP_NAME (default sample-angular-app).

set -euo pipefail

AWS_REGION="${AWS_REGION:-us-east-1}"
STACK_NAME="${STACK_NAME:-sample-angular-app-site}"
APP_NAME="${APP_NAME:-sample-angular-app}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEMPLATE_FILE="$REPO_ROOT/infra/static-site.yaml"
BUILD_DIR="$REPO_ROOT/dist/my-app/browser"

log() { echo "[deploy-static-site] $*" >&2; }

cmd_build() {
  log "Installing dependencies (npm ci) and running tests + production build"
  cd "$REPO_ROOT"
  # This repo's build tooling lives in devDependencies; a NODE_ENV=production
  # shell (common in CI/agent sandboxes) makes `npm ci` skip them, so force
  # dev deps in for this install regardless of the ambient NODE_ENV.
  NODE_ENV=development npm ci --include=dev
  NODE_ENV=development npx ng test --watch=false
  NODE_ENV=development npx ng build --configuration production
  if [ ! -f "$BUILD_DIR/index.html" ]; then
    log "ERROR: expected build output at $BUILD_DIR/index.html, not found"
    exit 1
  fi
}

# Reconcile a stack left in a non-actionable state (e.g. a prior run that
# failed before any resource finished creating) so a retry doesn't collide
# with a half-created stack instead of updating/creating cleanly.
reconcile_stack_state() {
  local status
  status="$(aws cloudformation describe-stacks --region "$AWS_REGION" \
    --stack-name "$STACK_NAME" \
    --query 'Stacks[0].StackStatus' --output text 2>/dev/null || true)"

  if [ "$status" = "ROLLBACK_COMPLETE" ] || [ "$status" = "DELETE_FAILED" ]; then
    log "Stack $STACK_NAME is in $status; deleting before redeploying so retries don't collide with a half-created stack"
    aws cloudformation delete-stack --region "$AWS_REGION" --stack-name "$STACK_NAME"
    aws cloudformation wait stack-delete-complete --region "$AWS_REGION" --stack-name "$STACK_NAME"
  fi
}

cmd_stack() {
  log "Validating template"
  aws cloudformation validate-template --region "$AWS_REGION" --template-body "file://$TEMPLATE_FILE" >/dev/null

  reconcile_stack_state

  log "Applying stack $STACK_NAME (create if missing, update if changed)"
  aws cloudformation deploy \
    --region "$AWS_REGION" \
    --stack-name "$STACK_NAME" \
    --template-file "$TEMPLATE_FILE" \
    --parameter-overrides "AppName=$APP_NAME" \
    --no-fail-on-empty-changeset
}

stack_output() {
  aws cloudformation describe-stacks --region "$AWS_REGION" --stack-name "$STACK_NAME" \
    --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text
}

cmd_upload() {
  if [ ! -f "$BUILD_DIR/index.html" ]; then
    log "ERROR: no build output at $BUILD_DIR; run '$0 build' first"
    exit 1
  fi
  local bucket dist_id
  bucket="$(stack_output BucketName)"
  dist_id="$(stack_output DistributionId)"
  if [ -z "$bucket" ] || [ -z "$dist_id" ]; then
    log "ERROR: could not read BucketName/DistributionId from stack $STACK_NAME outputs; run '$0 stack' first"
    exit 1
  fi

  log "Syncing hashed assets to s3://$bucket (long-lived cache, immutable)"
  aws s3 sync "$BUILD_DIR" "s3://$bucket/" --region "$AWS_REGION" \
    --delete --exclude index.html \
    --cache-control "public,max-age=31536000,immutable"

  log "Uploading index.html (no-cache, so a new deploy is picked up immediately)"
  aws s3 cp "$BUILD_DIR/index.html" "s3://$bucket/index.html" --region "$AWS_REGION" \
    --cache-control "no-cache"

  log "Creating CloudFront invalidation for distribution $dist_id"
  local invalidation_id
  invalidation_id="$(aws cloudfront create-invalidation --distribution-id "$dist_id" \
    --paths "/*" --query 'Invalidation.Id' --output text)"
  log "Waiting for invalidation $invalidation_id to complete"
  aws cloudfront wait invalidation-completed --distribution-id "$dist_id" --id "$invalidation_id"
}

cmd_url() {
  stack_output SiteUrl
}

cmd_status() {
  aws cloudformation describe-stacks --region "$AWS_REGION" --stack-name "$STACK_NAME" \
    --query 'Stacks[0].{Status:StackStatus,Outputs:Outputs}'
}

cmd_cleanup() {
  log "This deletes the $STACK_NAME stack (S3 bucket, CloudFront distribution, OAC) and is destructive."
  local bucket
  bucket="$(stack_output BucketName || true)"
  if [ -n "$bucket" ]; then
    log "Emptying s3://$bucket before stack delete (CloudFormation cannot delete a non-empty bucket)"
    aws s3 rm "s3://$bucket" --region "$AWS_REGION" --recursive
  fi
  aws cloudformation delete-stack --region "$AWS_REGION" --stack-name "$STACK_NAME"
  log "Delete requested. Track with: aws cloudformation describe-stacks --region $AWS_REGION --stack-name $STACK_NAME"
}

cmd_deploy() {
  cmd_build
  cmd_stack
  cmd_upload
  log "Site URL: $(cmd_url)"
}

case "${1:-deploy}" in
  build) cmd_build ;;
  stack) cmd_stack ;;
  upload) cmd_upload ;;
  deploy) cmd_deploy ;;
  url) cmd_url ;;
  status) cmd_status ;;
  cleanup) cmd_cleanup ;;
  *) echo "Unknown command: ${1:-}" >&2; exit 2 ;;
esac
