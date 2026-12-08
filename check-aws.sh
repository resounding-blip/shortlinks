#!/usr/bin/env bash
# Checks that the build works in AWS: it applies its own copy of infra/, waits
# for the app's /docs to answer from the instance, makes a short link and
# follows it, destroys everything it made, and checks that nothing carrying
# its tag is left. Needs Terraform 1.17, the AWS CLI v2, uv, infra/backend.hcl,
# AWS_PROFILE=link-shortener signed in as ce-student, and the current branch
# pushed: the instance clones and runs the pushed commit, not the files on
# disk. Takes about 5 to 10 minutes. Run it yourself, in your own terminal,
# unpiped, never through Claude:
#   ./check-aws.sh
# Press Ctrl-C once only: Terraform stops cleanly, then the check destroys
# what it made. A second Ctrl-C can leave a resource out of the state.
#
# It never touches your own instance, security group, state or links: it
# copies infra/ to a temporary folder, never runs Terraform in infra/, and
# applies the copy under its own state key, <your account ID>/check/
# terraform.tfstate, with a security group named from link-shortener-check-
# and the tag Project = link-shortener-check. It refuses to run under any role
# but ce-student. Set REPO_URL to have the instance clone another repo than origin.

set -euo pipefail

# The AWS CLI otherwise opens long output in less, and the script looks stuck.
export AWS_PAGER=""
# Claude's settings point uv at .env.test; drop that, as check-build-works.sh does.
unset UV_ENV_FILE

region="eu-central-1"
check_tag="link-shortener-check"
long_url="https://www.python.org/downloads/"

# The check's own copy of infra/, made in step 5, and whether steps 12 to 14
# finished, so the cleanup has nothing left to do.
copy=""
finished=""
leftovers=""

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

# Every Terraform command runs in the check's own copy, never in infra/.
tf() {
    terraform -chdir="$copy" "$@"
}

# Answers the one label of resource type $1 in the copy's .tf files, or
# fails if there is none or more than one.
find_label() {
    local labels
    labels="$(cat "$copy"/*.tf | tr -d '\r' \
        | sed -n "s/^[[:space:]]*resource[[:space:]]*\"$1\"[[:space:]]*\"\([^\"]*\)\".*/\1/p")"
    case "$labels" in
        "") fail "infra/ has no resource \"$1\". The week's Terraform makes exactly one; check infra/ against README.md." ;;
        *$'\n'*) fail "infra/ has more than one resource \"$1\" (${labels//$'\n'/, }). The week's Terraform makes exactly one; remove the others." ;;
    esac
    printf '%s' "$labels"
}

# Sets leftovers to the IDs of every instance, pending, running, stopping or
# stopped, and every security group that carries the check's tag. Returns 1
# if AWS could not be asked. Never calls fail, so the cleanup always finishes.
find_leftovers() {
    local out id
    leftovers=""
    out="$(aws ec2 describe-instances --region "$region" \
        --filters "Name=tag:Project,Values=${check_tag}" \
        Name=instance-state-name,Values=pending,running,stopping,stopped \
        --query 'Reservations[].Instances[].InstanceId' --output text)" || return 1
    out="${out} $(aws ec2 describe-security-groups --region "$region" \
        --filters "Name=tag:Project,Values=${check_tag}" \
        --query 'SecurityGroups[].GroupId' --output text)" || return 1
    for id in $(printf '%s' "$out" | tr -d '\r'); do
        [ "$id" = "None" ] || leftovers="${leftovers:+${leftovers} }${id}"
    done
}

# Removes the check's state object. Only ever after find_leftovers found nothing.
remove_state() {
    aws s3 rm --region "$region" --only-show-errors "s3://${bucket}/${state_key}"
}

# How to look for leftovers yourself.
look_hint="Look with: aws ec2 describe-instances --region ${region} --filters Name=tag:Project,Values=${check_tag} Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId'"

# Runs whenever the script ends after step 8. Destroys what the check made,
# checks nothing is left, removes the state only then, and removes the copy.
clean_up() {
    local rc=$?
    if [ -z "$finished" ]; then
        # The check did not finish, so it never exits 0.
        [ "$rc" -ne 0 ] || rc=1
        # A Ctrl-C now reaches Terraform, which stops on its own; bash itself
        # carries on, so the rest of the cleanup still runs.
        trap 'echo "The cleanup is still running; wait for it." >&2' INT
        echo "== Cleanup: destroying what the check made" >&2
        if tf destroy -auto-approve -input=false && find_leftovers && [ -z "$leftovers" ]; then
            if remove_state; then
                echo "FAIL: the check did not finish (exit code ${rc}); everything it made is destroyed. Fix what the output above shows, then run this check again." >&2
            else
                echo "FAIL: the check did not finish (exit code ${rc}), and removing its empty state failed; its error is above. Nothing is left running: run this check again." >&2
            fi
        else
            [ -z "${leftovers:-}" ] || echo "Still left, carrying Project = ${check_tag}: ${leftovers}" >&2
            echo "FAIL: the cleanup did not finish: something the check made may be left. Run this check again, which destroys from the same state first; if the error above says refresh cached SSO token failed, run aws sso login --profile link-shortener before it. ${look_hint}" >&2
        fi
    fi
    rm -rf "$copy"
    exit "$rc"
}

cd "$(dirname "$0")"
started=$SECONDS

echo "== 1. Terraform, the AWS CLI and uv answer"
missing=""
if ! terraform version >/dev/null 2>&1; then
    missing="Terraform is not installed: install Terraform 1.17 by the steps for your system at https://developer.hashicorp.com/terraform/install"
fi
if ! aws --version >/dev/null 2>&1; then
    missing="${missing:+${missing} }The AWS CLI is not installed: install the AWS CLI v2 by the steps for your system at https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
fi
if ! uv --version >/dev/null 2>&1; then
    missing="${missing:+${missing} }uv is not installed: install uv 0.13.10 by the steps for your system at https://docs.astral.sh/uv/getting-started/installation/"
fi
[ -z "$missing" ] || fail "$missing"
tf_version="$(terraform version | tr -d '\r')"
echo "${tf_version%%$'\n'*}; $(aws --version | tr -d '\r'); $(uv --version | tr -d '\r')."

echo "== 2. infra/backend.hcl exists"
[ -f infra/backend.hcl ] || fail "infra/backend.hcl is missing. Write it as README.md shows under \"Where the state lives\", with these four settings, then run this check again:
  bucket       = \"<the bucket your instructor names>\"
  key          = \"<your account ID>/cluster/terraform.tfstate\"
  region       = \"eu-central-1\"
  use_lockfile = true"
bucket="$(tr -d '\r' < infra/backend.hcl \
    | sed -n 's/^[[:space:]]*bucket[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p')"
bucket="${bucket%%$'\n'*}"
[ -n "$bucket" ] || fail "infra/backend.hcl has no line bucket = \"...\". Write it as README.md shows under \"Where the state lives\", then run this check again."
echo "infra/backend.hcl names the bucket."

echo "== 3. Who the check is signed in as"
# Its error, if any, goes straight to the terminal.
identity="$(aws sts get-caller-identity --region "$region" --query '[Arn,Account]' --output text)" \
    || fail "aws sts get-caller-identity failed. Its error is above. If it says the token or the SSO session has expired, run: aws sso login --profile link-shortener. If it says it cannot find credentials or the profile, run in this terminal: export AWS_PROFILE=link-shortener. Then run this check again."
read -r arn account <<<"$(printf '%s' "$identity" | tr -d '\r')"
echo "$arn"
case "$arn" in
    arn:aws:sts::*:assumed-role/AWSReservedSSO_ce-student_*/*) ;;
    *) fail "this terminal is signed in as another role or account, not ce-student. The check will not apply there: the course's guardrails bind only the ce-student role in your own account. Run in this terminal: export AWS_PROFILE=link-shortener, then aws sso login --profile link-shortener if it asks you to sign in, then run this check again." ;;
esac
[[ "$account" =~ ^[0-9]{12}$ ]] || fail "get-caller-identity answered no 12-digit account ID. Run it yourself and read its answer: aws sts get-caller-identity --no-cli-pager"
state_key="${account}/check/terraform.tfstate"
echo "Signed in as ce-student; the check's state is ${state_key}."

echo "== 4. The values the instance runs with"
my_ip="$(curl -fsS --max-time 10 https://checkip.amazonaws.com | tr -d '[:space:]')" \
    || fail "could not read your address from https://checkip.amazonaws.com. Its error is above; check that this computer is online, then run this check again."
[[ "$my_ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] \
    || fail "https://checkip.amazonaws.com answered \"${my_ip}\", not an IPv4 address. Run this check again in a minute."
my_ip="${my_ip}/32"
echo "my_ip: ${my_ip}"

if [ -n "${REPO_URL:-}" ]; then
    repo_url="$REPO_URL"
    push_to="\"\$REPO_URL\""
else
    repo_url="$(git remote get-url origin | tr -d '\r')" \
        || fail "this clone has no remote origin. Clone your app's repo from GitHub, or add it with: git remote add origin https://github.com/<you>/<repo>.git"
    push_to="origin"
fi
# The instance clones with no key, so a GitHub address in SSH form becomes HTTPS.
case "$repo_url" in
    git@github.com:*) repo_url="https://github.com/${repo_url#git@github.com:}" ;;
esac
echo "repo_url: ${repo_url}"
# No prompt and no saved login, such as macOS's keychain: the instance has neither.
remote_refs="$(GIT_TERMINAL_PROMPT=0 git -c credential.helper= ls-remote "$repo_url" | tr -d '\r')" \
    || fail "git ls-remote ${repo_url} failed. Its error is above. The repo is private or unreachable, and the instance clones it with no credentials: make it public on GitHub, or check the address, then run this check again."

# user-data.sh clones with --branch, which takes a branch or a tag, never a commit.
head_commit="$(git rev-parse HEAD)"
if git_ref="$(git symbolic-ref --short -q HEAD)"; then
    ref_kind="branch"
    remote_commit="$(awk -v r="refs/heads/${git_ref}" '$2 == r { print $1 }' <<<"$remote_refs")"
else
    tags="$(git tag --points-at HEAD)"
    git_ref="${tags%%$'\n'*}"
    [ -n "$git_ref" ] || fail "HEAD is detached and no tag points at it. The instance clones a branch or a tag, never a commit: switch to your branch with git switch <branch>, or tag this commit and push the tag, then run this check again."
    ref_kind="tag"
    # A tag's own object, if it is annotated, is not the commit: read its peeled ^{} line.
    remote_commit="$(awk -v r="refs/tags/${git_ref}^{}" '$2 == r { print $1 }' <<<"$remote_refs")"
    [ -n "$remote_commit" ] \
        || remote_commit="$(awk -v r="refs/tags/${git_ref}" '$2 == r { print $1 }' <<<"$remote_refs")"
fi
[ -n "$remote_commit" ] \
    || fail "the ${ref_kind} ${git_ref} is not on ${repo_url}, and the instance clones it from there. Push it with: git push ${push_to} ${git_ref}, then run this check again."
[ "$remote_commit" = "$head_commit" ] \
    || fail "the ${ref_kind} ${git_ref} on ${repo_url} is at ${remote_commit:0:7}, but HEAD is ${head_commit:0:7}, and the instance runs what is pushed. Push it with: git push ${push_to} ${git_ref}, then run this check again."
echo "git_ref: ${git_ref}, the ${ref_kind}, at ${head_commit:0:7} on ${repo_url}."
export TF_VAR_my_ip="$my_ip" TF_VAR_repo_url="$repo_url" TF_VAR_git_ref="$git_ref"

echo "== 5. The check's own copy of infra/"
copy="$(mktemp -d)"
# Until the cleanup's trap is set in step 8, a failure only removes the copy.
trap 'rm -rf "$copy"' EXIT
# Everything but Terraform's downloads, any state, saved plan or values, your
# backend.hcl and saved console output. infra/ is only read.
tar -C infra -cf - --exclude=.terraform --exclude='*.tfstate*' --exclude=tfplan \
    --exclude='*.tfvars' --exclude=backend.hcl --exclude=console-output . \
    | tar -C "$copy" -xf - \
    || fail "copying infra/ to ${copy} failed. Its error is above; check that infra/ and your temporary folder can be read and written, then run this check again."
echo "infra/ is copied to ${copy}."

echo "== 6. The check's own name and tag"
sg_label="$(find_label aws_security_group)"
instance_label="$(find_label aws_instance)"
# Terraform merges a file whose name ends _override.tf into the blocks it
# names; a nested block in it, such as default_tags, replaces the original's.
cat > "$copy/check_aws_override.tf" <<EOF
# Written by check-aws.sh: the check's own tag and names, never your own
provider "aws" {
  default_tags {
    tags = { Project = "${check_tag}" }
  }
}

resource "aws_security_group" "${sg_label}" {
  name        = null
  name_prefix = "${check_tag}-"
}

resource "aws_instance" "${instance_label}" {
  tags = { Name = "${check_tag}" }
}
EOF
# Outputs are new blocks, which an override file cannot hold.
cat > "$copy/check_aws_outputs.tf" <<EOF
output "check_aws_instance_id" {
  value = aws_instance.${instance_label}.id
}

output "check_aws_public_ip" {
  value = aws_instance.${instance_label}.public_ip
}
EOF
echo "aws_security_group.${sg_label} is named from ${check_tag}-, and everything is tagged Project = ${check_tag}."

echo "== 7. The check's own state"
cat > "$copy/check_aws_backend.hcl" <<EOF
bucket       = "${bucket}"
key          = "${state_key}"
region       = "${region}"
use_lockfile = true
EOF
start=$SECONDS
# -reconfigure: the copy has no .terraform/, and the check never migrates a state.
tf init -reconfigure -input=false -backend-config=check_aws_backend.hcl \
    || fail "terraform init failed. Its error is above. If it says No valid credential sources found or refresh cached SSO token failed, your sign-in expired: run aws sso login --profile link-shortener, then this check again. A 403 Forbidden means this profile cannot reach the bucket in infra/backend.hcl: check its bucket line."
echo "init took $((SECONDS - start)) seconds."

echo "== 8. Anything an earlier run left is destroyed"
tf destroy -auto-approve -input=false \
    || fail "destroying what an earlier run left failed. Its error is above. If it says Error acquiring the state lock, another run of this check is live: wait for it to end, then run this check again."
trap clean_up EXIT
# On Ctrl-C or a kill, bash first lets the running command, such as
# terraform apply, stop cleanly, then exits through clean_up.
trap 'exit 130' INT
trap 'exit 143' TERM

echo "== 9. apply"
start=$SECONDS
tf apply -auto-approve -input=false \
    || fail "terraform apply failed. Its error is above; the cleanup below destroys whatever it made."
echo "apply took $((SECONDS - start)) seconds."
instance_id="$(tf output -raw check_aws_instance_id | tr -d '\r')"
public_ip="$(tf output -raw check_aws_public_ip | tr -d '\r')"
base="http://${public_ip}:8000"
echo "The instance is ${instance_id}, at ${base}."

echo "== 10. /docs answers from the instance"
start=$SECONDS
until curl -fs -o /dev/null --max-time 5 "${base}/docs"; do
    if [ $((SECONDS - start)) -ge 360 ]; then
        aws ec2 get-console-output --region "$region" --instance-id "$instance_id" --latest --output text \
            | tr -d '\r' | tail -n 40 || true
        fail "${base}/docs did not answer within 6 minutes of apply. The console output above shows how far the startup script got."
    fi
    sleep 10
done
echo "GET /docs answered $((SECONDS - start)) seconds after apply."

echo "== 11. A link is created and redirects"
# The same as check-build-works.sh's.

# Answers "<status> <location>" for GET /<code>, without following a redirect.
follow() {
    curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "${base}/$1" \
        || fail "GET /$1 got no answer."
}

# Creates a link at $base and follows it: a temporary redirect to the address
# sent. Leaves its code in link_code.
create_and_follow() {
    local response status body result location
    # Create a link. Any 2xx will do; the code comes out of the JSON with Python,
    # because jq may not be installed.
    response="$(curl -s -w '\n%{http_code}' -X POST "${base}/links" \
        -H "Content-Type: application/json" -d "{\"url\": \"${long_url}\"}")" \
        || fail "POST /links got no answer."
    status="${response##*$'\n'}"
    body="${response%$'\n'*}"
    case "$status" in
        2??) ;;
        *) fail "POST /links answered ${status}, not 2xx. Its body: ${body}" ;;
    esac
    link_code="$(printf '%s' "$body" | uv run python -c 'import json, sys; sys.stdout.write(json.load(sys.stdin)["code"])')" \
        || fail "POST /links answered ${status}, but its body has no \"code\": ${body}"
    echo "POST /links answered ${status} with code ${link_code}."

    # Follow the link: a temporary redirect (302 or 307) whose location is
    # exactly the address sent.
    result="$(follow "$link_code")"
    status="${result%% *}"
    location="${result#* }"
    case "$status" in
        302|307) ;;
        *) fail "GET /${link_code} answered ${status}, not a temporary redirect (302 or 307)." ;;
    esac
    [ "$location" = "$long_url" ] || fail "GET /${link_code} redirected to \"${location}\", not \"${long_url}\"."
    echo "GET /${link_code} answered ${status} with location ${long_url}."
}

create_and_follow

echo "== 12. destroy"
start=$SECONDS
tf destroy -auto-approve -input=false \
    || fail "terraform destroy failed. Its error is above; the cleanup below tries again."
echo "destroy took $((SECONDS - start)) seconds."

echo "== 13. Nothing carrying Project = ${check_tag} is left"
find_leftovers || fail "could not list instances and security groups. The error is above; the cleanup below tries again."
[ -z "$leftovers" ] \
    || fail "still left after destroy, carrying Project = ${check_tag}: ${leftovers}. Run this check again, which destroys from the same state first. ${look_hint}"
state_left="$(tf state list | tr -d '\r')"
[ -z "$state_left" ] \
    || fail "the check's state still records: ${state_left//$'\n'/, }. Run this check again, which destroys from the same state first."
echo "No instance or security group carries the tag, and the check's state is empty."

echo "== 14. The check's empty state is removed"
remove_state || fail "removing the check's empty state failed. Its error is above; nothing is left running, so run this check again."
finished="yes"
rm -rf "$copy"
echo "The check's state is removed."

echo "The check took $((SECONDS - started)) seconds."
echo "PASS: the build works in AWS."
