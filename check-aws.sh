#!/usr/bin/env bash
# Checks that the build works in AWS: it applies its own copy of infra/, waits
# for two nodes to be Ready, one in each zone, checks that a second plan shows
# no changes, destroys everything it made, and checks that nothing is left.
# Needs Terraform 1.17, the AWS CLI v2, kubectl 1.37, infra/backend.hcl, and
# AWS_PROFILE=link-shortener signed in as ce-student. Takes about 20 minutes.
# Start it before 19:00: at 20:00 a guard deletes every cluster but the oldest.
# Run it yourself, in your own terminal, unpiped, never through Claude:
#   ./check-aws.sh
# Press Ctrl-C once only: Terraform stops cleanly, then the check destroys
# what it made. A second Ctrl-C can leave a resource out of the state.
#
# It never touches your own cluster, state or kubectl settings: it copies
# infra/ to a temporary folder, never runs Terraform in infra/, and applies the
# copy under its own state key, <your account ID>/check/terraform.tfstate, with
# the variable name set to link-shortener-check, which renames the cluster, the
# roles, the VPC and the Project tag. kubectl uses a kubeconfig of its own, in
# the same temporary folder. It refuses to run under any role but ce-student.

set -euo pipefail

# The AWS CLI otherwise opens long output in less, and the script looks stuck.
export AWS_PAGER=""

region="eu-central-1"
check_name="link-shortener-check"
# infra/ names everything after this variable, so the copy never shares a name
# with your own cluster.
export TF_VAR_name="$check_name"

# The check's temporary folder, made below, and what is in it.
work=""
copy=""
kubeconfig=""
bucket=""

finished=""   # set when nothing is left for the cleanup to do
why=""        # what the check failed on, repeated in the last line
leftovers=""  # what find_leftovers found
vpcs=""       # every VPC and disk the check made, separated by commas, noted
disks=""      # before each destroy: afterwards nothing says whose they were
not_noted=""  # set if AWS could not be asked for them

fail() {
    why="$1"
    echo "FAIL: $1" >&2
    exit 1
}

# Copies its input to its output with every 12-digit number, such as your
# account ID, and the state bucket's name hidden. It ignores Ctrl-C, so
# Terraform can still print how it stops. Twelve [0-9], because some awks do
# not know {12}.
mask() {
    (
        trap '' INT
        exec awk -v bucket="$bucket" '{
            if (bucket != "") gsub(bucket, "<bucket>")
            gsub(/[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]/, "************")
            print
            fflush()
        }'
    )
}

# Runs a command whose answer the script reads. Its errors are masked.
ask() {
    local rc=0
    "$@" 2> "$work/errors" || rc=$?
    mask < "$work/errors" >&2
    return "$rc"
}

# Runs Terraform in the check's own copy, never in infra/. Its output is
# masked, and kept in $work/log.
tf() {
    terraform -chdir="$copy" "$@" 2>&1 | mask | (trap '' INT; exec tee "$work/log")
}

# Every kubectl command uses the check's own kubeconfig, never yours, so it can
# neither see nor change your cluster or current context.
check_kubectl() {
    ask kubectl --kubeconfig "$kubeconfig" "$@"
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

# Answers the IDs of the check's instances. EKS makes them, not Terraform, so
# they carry EKS's tag and not Project.
check_instances() {
    ask aws ec2 describe-instances --region "$region" \
        --filters "Name=tag:eks:cluster-name,Values=${check_name}" \
        Name=instance-state-name,Values=pending,running,stopping,stopped \
        --query 'Reservations[].Instances[].InstanceId' --output text
}

# Answers list $1 with the IDs in $2 added, each once, separated by commas.
add_ids() {
    local list="$1" id
    for id in $(printf '%s' "$2" | tr -d '\r'); do
        case ",${list}," in
            *",${id},"*|*,None,*) ;;
            *) [ "$id" = "None" ] || list="${list:+${list},}${id}" ;;
        esac
    done
    printf '%s' "$list"
}

# Notes the check's VPC and its nodes' disks while both can still be found.
# EKS puts no tag on the disks, and none that all network interfaces share.
note_ids() {
    local out
    out="$(ask aws ec2 describe-vpcs --region "$region" \
        --filters "Name=tag:Project,Values=${check_name}" \
        --query 'Vpcs[].VpcId' --output text)" || return 1
    vpcs="$(add_ids "$vpcs" "$out")"
    out="$(ask aws ec2 describe-instances --region "$region" \
        --filters "Name=tag:eks:cluster-name,Values=${check_name}" \
        --query 'Reservations[].Instances[].BlockDeviceMappings[].Ebs.VolumeId' --output text)" || return 1
    disks="$(add_ids "$disks" "$out")"
}

# Adds the IDs in $2 to leftovers, each after the word $1.
add_leftovers() {
    local id
    for id in $(printf '%s' "$2" | tr -d '\r'); do
        [ "$id" = "None" ] || leftovers="${leftovers:+${leftovers}, }$1 ${id}"
    done
}

# Sets leftovers to everything of the check's that is still in AWS. Returns 1
# if AWS could not be asked. Never calls fail, so the cleanup always finishes.
find_leftovers() {
    local out groups
    leftovers=""
    out="$(ask aws eks list-clusters --region "$region" \
        --query "clusters[?@=='${check_name}']" --output text)" || return 1
    add_leftovers cluster "$out"
    if [ -n "$leftovers" ]; then
        groups="$(ask aws eks list-nodegroups --region "$region" --cluster-name "$check_name" \
            --query nodegroups --output text)" || return 1
        add_leftovers "node group" "$groups"
    fi
    out="$(check_instances)" || return 1
    add_leftovers instance "$out"
    out="$(ask aws ec2 describe-vpcs --region "$region" \
        --filters "Name=tag:Project,Values=${check_name}" \
        --query 'Vpcs[].VpcId' --output text)" || return 1
    add_leftovers VPC "$out"
    out="$(ask aws iam list-roles \
        --query "Roles[?starts_with(RoleName, '${check_name}')].RoleName" --output text)" || return 1
    add_leftovers role "$out"
    # Filters, not --volume-ids, which answers an error for a disk that is gone.
    if [ -n "$vpcs" ]; then
        out="$(ask aws ec2 describe-network-interfaces --region "$region" \
            --filters "Name=vpc-id,Values=${vpcs}" \
            --query 'NetworkInterfaces[].NetworkInterfaceId' --output text)" || return 1
        add_leftovers "network interface" "$out"
    fi
    if [ -n "$disks" ]; then
        out="$(ask aws ec2 describe-volumes --region "$region" \
            --filters "Name=volume-id,Values=${disks}" \
            --query 'Volumes[].VolumeId' --output text)" || return 1
        add_leftovers disk "$out"
    fi
}

# Looks for leftovers for up to 2 minutes, because AWS can still list a thing
# for a while after deleting it. Returns 0 only if AWS answered and nothing is
# left.
nothing_left() {
    local start=$SECONDS
    while :; do
        find_leftovers || return 1
        [ -n "$leftovers" ] || break
        [ $((SECONDS - start)) -lt 120 ] || return 1
        sleep 10
    done
    if [ -n "$not_noted" ]; then
        echo "The check could not note its disks and VPC before destroying them, so it cannot tell if one is left." >&2
        return 1
    fi
}

# Destroys what the state records. AWS may refuse to delete a cluster or node
# group it is still creating, so a refusal like that is tried again each
# minute, for up to 45 minutes, and so is a destroy that Ctrl-C stopped.
destroy_all() {
    local start=$SECONDS
    while :; do
        note_ids || { sleep 5 || true; note_ids; } || { sleep 5 || true; note_ids; } || not_noted="yes"
        if tf destroy -auto-approve -input=false; then
            return 0
        fi
        grep -qE 'ResourceInUseException|InvalidRequestException|InvalidParameterException|DependencyViolation|Interrupt received' "$work/log" \
            || return 1
        [ $((SECONDS - start)) -lt 2700 ] || return 1
        echo "Not everything could be deleted yet; its error is above. Trying again in a minute." >&2
        sleep 60 || true
    done
}

# Removes the check's state object. Only ever after nothing_left said so.
remove_state() {
    ask aws s3 rm --region "$region" --only-show-errors "s3://${bucket}/${state_key}"
}

# Prints the end of each node's own output, and what usually keeps nodes out.
explain_nodes() {
    local ids id
    ids="$(check_instances | tr -d '\r')" || ids=""
    for id in $ids; do
        [ "$id" != "None" ] || continue
        echo "-- The end of ${id}'s console output:"
        ask aws ec2 get-console-output --region "$region" --instance-id "$id" --latest --output text \
            | tr -d '\r' | tail -n 40 | mask || true
    done
    echo "-- Check these in infra/, in this order:"
    echo "   1. The route table has a route from 0.0.0.0/0 to the internet gateway, and is associated with both subnets."
    echo "   2. Both subnets have map_public_ip_on_launch = true."
    echo "   3. The VPC has enable_dns_support and enable_dns_hostnames both true."
    echo "   4. The nodes' role has AmazonEKSWorkerNodePolicy, AmazonEKS_CNI_Policy and AmazonEC2ContainerRegistryPullOnly."
}

# Runs whenever the script ends before or in step 6, when this run has made
# nothing yet. Removes the folder, and makes FAIL the last line.
stop_early() {
    local rc=$?
    [ "$rc" -ne 0 ] || rc=1
    if [ -z "$why" ]; then
        echo "FAIL: the check was stopped before it made anything (exit code ${rc}). If it was destroying what an earlier run left, some of that may still be there, and it costs money: run this check again, which destroys it first." >&2
    fi
    rm -rf "$work"
    exit "$rc"
}

# Runs whenever the script ends after step 6. Destroys what the check made,
# checks nothing is left, removes the state only then, and removes the folder.
clean_up() {
    local rc=$?
    if [ -z "$finished" ]; then
        # The check did not finish, so it never exits 0.
        [ "$rc" -ne 0 ] || rc=1
        # A Ctrl-C now still reaches Terraform, which stops; destroy_all then
        # starts it again, because bash itself carries on.
        trap 'echo "The cleanup is still running; wait for it." >&2' INT TERM HUP
        [ -n "$why" ] || why="the check was stopped before it finished (exit code ${rc})."
        echo "== Cleanup: destroying what the check made" >&2
        if destroy_all && nothing_left; then
            if remove_state; then
                echo "FAIL: ${why} Everything the check made is destroyed." >&2
            else
                echo "FAIL: ${why} Everything the check made is destroyed, but removing its empty state failed; that error is above. The next run uses it again." >&2
            fi
        else
            [ -z "$leftovers" ] || echo "Still left in AWS: ${leftovers}." >&2
            echo "FAIL: ${why} The cleanup did not finish either, so something the check made may be left, and it costs money. Run this check again, which destroys from the same state first; if the error above says refresh cached SSO token failed, run aws sso login --profile link-shortener before it. If it fails the same way again, ask your instructor." >&2
        fi
    fi
    rm -rf "$work"
    exit "$rc"
}

cd "$(dirname "$0")"
started=$SECONDS
work="$(mktemp -d)"
copy="$work/infra"
kubeconfig="$work/kubeconfig"
# Until the cleanup's trap is set in step 6, there is nothing to destroy.
trap stop_early EXIT
# On Ctrl-C or a kill, bash first lets the running command, such as
# terraform apply, stop cleanly, then exits through the trap on EXIT.
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

echo "== 1. Terraform, the AWS CLI and kubectl answer"
missing=""
if ! terraform version >/dev/null 2>&1; then
    missing="Terraform is not installed: install Terraform 1.17 by the steps for your system at https://developer.hashicorp.com/terraform/install"
fi
if ! aws --version >/dev/null 2>&1; then
    missing="${missing:+${missing} }The AWS CLI is not installed: install the AWS CLI v2 by the steps for your system at https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
fi
if ! kubectl version --client >/dev/null 2>&1; then
    missing="${missing:+${missing} }kubectl is not installed: install kubectl 1.37 by the steps for your system at https://kubernetes.io/docs/tasks/tools/"
fi
[ -z "$missing" ] || fail "$missing"
tf_version="$(terraform version | tr -d '\r')"
kubectl_version="$(kubectl version --client | tr -d '\r')"
echo "${tf_version%%$'\n'*}; $(aws --version | tr -d '\r'); kubectl ${kubectl_version%%$'\n'*}."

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
identity="$(ask aws sts get-caller-identity --region "$region" --query '[Arn,Account]' --output text)" \
    || fail "aws sts get-caller-identity failed. Its error is above. If it says the token or the SSO session has expired, run: aws sso login --profile link-shortener. If it says it cannot find credentials or the profile, run in this terminal: export AWS_PROFILE=link-shortener. Then run this check again."
read -r arn account <<<"$(printf '%s' "$identity" | tr -d '\r')"
printf '%s\n' "$arn" | mask
case "$arn" in
    arn:aws:sts::*:assumed-role/AWSReservedSSO_ce-student_*/*) ;;
    *) fail "this terminal is signed in as another role or account, not ce-student. The check will not apply there: the course's guardrails bind only the ce-student role in your own account. Run in this terminal: export AWS_PROFILE=link-shortener, then aws sso login --profile link-shortener if it asks you to sign in, then run this check again." ;;
esac
[[ "$account" =~ ^[0-9]{12}$ ]] || fail "get-caller-identity answered no 12-digit account ID. Run it yourself and read its answer: aws sts get-caller-identity --no-cli-pager"
state_key="${account}/check/terraform.tfstate"
echo "Signed in as ce-student; the check's state is <your account ID>/check/terraform.tfstate."

echo "== 4. The check's own copy of infra/"
mkdir "$copy"
# Everything but Terraform's downloads, any state, saved plan or values, your
# backend.hcl and saved console output. infra/ is only read.
tar -C infra -cf - --exclude=.terraform --exclude='*.tfstate*' --exclude=tfplan \
    --exclude='*.tfvars' --exclude='*.tfvars.json' --exclude=backend.hcl --exclude=console-output . \
    | tar -C "$copy" -xf - \
    || fail "copying infra/ to ${copy} failed. Its error is above; check that infra/ and your temporary folder can be read and written, then run this check again."
group_label="$(find_label aws_eks_node_group)"
# A healthy node group takes about 2 minutes. One whose nodes cannot join takes
# over 33 to fail, so the check's copy gives up after 5. Terraform merges a file
# whose name ends _override.tf into the blocks it names.
cat > "$copy/check_aws_override.tf" <<EOF
resource "aws_eks_node_group" "${group_label}" {
  timeouts {
    create = "5m"
  }
}
EOF
echo "infra/ is copied to ${copy}; the copy is named ${check_name}."

echo "== 5. The check's own state"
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

echo "== 6. Nothing of an earlier run is left"
destroy_all \
    || fail "destroying what an earlier run left failed. Its error is above. If it says Error acquiring the state lock and another run of this check is live, wait for it to end. If none is, a run that was killed left its lock behind: remove it with aws s3 rm \"s3://<the bucket in infra/backend.hcl>/<your account ID>/check/terraform.tfstate.tflock\". Then run this check again: it destroys what that run made."
[ -z "$not_noted" ] \
    || fail "AWS could not be asked which disks an earlier run made; the error is above. If it says the token or the SSO session has expired, run: aws sso login --profile link-shortener. Then run this check again."
nothing_left \
    || fail "something named ${check_name} is in AWS already, but not in the check's state, so the check cannot destroy it: ${leftovers:-AWS could not be asked; the error is above}. Ask your instructor before you delete it, then run this check again."
echo "Nothing named ${check_name} is in AWS."
trap clean_up EXIT

echo "== 7. The plan names only the check's own copy"
tf plan -input=false -out=check.tfplan \
    || fail "terraform plan failed. Its error is above."
planned="$(ask terraform -chdir="$copy" show -no-color check.tfplan | tr -d '\r')" \
    || fail "terraform show failed. Its error is above."
# Terraform says nothing when infra/ ignores the variable name, and would then
# make a second cluster under your own cluster's name.
other_names="$(sed -n 's/^ *+ name  *= *//p' <<<"$planned" | grep -v "^\"${check_name}" || true)"
[ -z "$other_names" ] \
    || fail "the plan would make something not named ${check_name}: ${other_names//$'\n'/, }. In infra/, build the cluster's and both roles' names from var.name."
grep -q "^ *+ cluster_name  *= \"${check_name}\"\$" <<<"$planned" \
    || fail "the plan's node group is not in a cluster named ${check_name}. In infra/, the cluster's name must be var.name."
grep -q "\"Project\" *= \"${check_name}\"\$" <<<"$planned" \
    || fail "the plan does not tag anything Project = ${check_name}. In infra/versions.tf, default_tags must set Project = var.name."
echo "The cluster, the roles and the Project tag are named ${check_name}."

echo "== 8. apply"
start=$SECONDS
if ! tf apply -input=false check.tfplan; then
    if grep -q 'waiting for EKS Node Group' "$work/log"; then
        explain_nodes
        fail "the node group was not ready within 5 minutes, so its nodes most likely cannot reach the cluster. The nodes' own output and what to check are above."
    fi
    fail "terraform apply failed. Its error is above the cleanup's output. If it names a limit on node groups or machines, your account may hold four at most, and the check needs two of them."
fi
echo "apply took $((SECONDS - start)) seconds."

echo "== 9. Two nodes are Ready, one in each zone"
ask aws eks update-kubeconfig --region "$region" --name "$check_name" --alias "$check_name" \
    --kubeconfig "$kubeconfig" | mask \
    || fail "aws eks update-kubeconfig failed. Its error is above."
start=$SECONDS
answered=""
while :; do
    if nodes="$(check_kubectl get nodes --no-headers -L topology.kubernetes.io/zone | tr -d '\r')"; then
        answered="yes"
    else
        nodes=""
    fi
    # The second column is the status, the last the zone.
    counts="$(awk 'NF { n++ } $2 == "Ready" { r++; if (!($NF in z)) { z[$NF]; k++ } } END { print n + 0, r + 0, k + 0 }' <<<"$nodes")"
    [ "$counts" != "2 2 2" ] || break
    if [ $((SECONDS - start)) -ge 180 ]; then
        [ -n "$answered" ] \
            || fail "kubectl could not reach the check's cluster for 3 minutes. Its error is above the cleanup's output. If it says the token or the SSO session has expired, run: aws sso login --profile link-shortener. Then run this check again."
        printf '%s\n' "$nodes"
        explain_nodes
        read -r all ready zones <<<"$counts"
        fail "3 minutes after apply the cluster has ${all} nodes, ${ready} of them Ready, in ${zones} zones. It needs two, both Ready, in two zones."
    fi
    sleep 5
done
printf '%s\n' "$nodes"
echo "Two nodes are Ready, in two zones, $((SECONDS - start)) seconds after apply."

echo "== 10. A second plan shows no changes"
rc=0
tf plan -input=false -detailed-exitcode || rc=$?
case "$rc" in
    0) ;;
    2) fail "a second plan, straight after apply, wants to change something. The plan is above the cleanup's output; make infra/ say what AWS answers." ;;
    *) fail "the second terraform plan failed. Its error is above the cleanup's output." ;;
esac

echo "== 11. destroy"
start=$SECONDS
destroy_all \
    || fail "terraform destroy failed. Its error is above the cleanup's output."
echo "destroy took $((SECONDS - start)) seconds."

echo "== 12. Nothing of the check's is left"
[ -n "$vpcs" ] && [ -n "$disks" ] \
    || fail "the check found no VPC or no disk of its own before destroy, so it cannot tell if one is left."
nothing_left \
    || fail "after destroy, still left in AWS: ${leftovers:-AWS could not be asked; the error is above the cleanup output}."
state_left="$(ask terraform -chdir="$copy" state list | tr -d '\r')" \
    || fail "terraform state list failed. Its error is above the cleanup's output."
[ -z "$state_left" ] \
    || fail "after destroy, the check's state still records: ${state_left//$'\n'/, }."
echo "No cluster, node group, instance, VPC, role, network interface or disk of the check's is left, and its state is empty."

echo "== 13. The check's empty state is removed"
remove_state || fail "removing the check's empty state failed. Its error is above the cleanup's output."
finished="yes"
echo "The check's state is removed."

echo "The check took $((SECONDS - started)) seconds."
echo "PASS: the build works in AWS."
