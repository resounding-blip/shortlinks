# link-shortener

A FastAPI link shortener for Saalwerk, a live-events company. Staff send a long address to the app and get back a short code to print on a poster QR code or put in a ticket SMS; anyone who opens the short link is redirected to the long address. Links are kept in PostgreSQL, run beside the app with Docker Compose, so they survive a restart.

## What each file is for

| File | What it is for |
| --- | --- |
| `app/main.py` | The app: `POST /links` makes a short code for an address, `GET /{code}` redirects to it, `GET /health` answers `200` while the app runs |
| `tests/` | The pytest tests for the two routes, run against the `links_test` database |
| `schema.sql` | The `links` table; the app runs it at startup, and it changes nothing if the table is there |
| `compose.yaml` | Runs the app and PostgreSQL 18 together: `app`, built from the `Dockerfile`, and `db`, with its data in a named volume |
| `kind-config.yaml` | A one-node local Kubernetes cluster made with kind, its Kubernetes version pinned by digest, the laptop's port 8080 mapped to the app |
| `k8s/` | The Kubernetes manifests: three copies of the app behind one Service, and PostgreSQL 18 as the StatefulSet `db` with its own volume |
| `infra/` | The Terraform for a network in AWS: the provider and versions, one VPC, two public subnets in two zones, an internet gateway, and the route table that sends the subnets' traffic out through it. Then an EKS cluster, its node group of two machines, and an IAM role for each |
| `infra/.terraform.lock.hcl` | The exact AWS provider version and its checksums, written by `terraform init`, so every machine uses the same provider. If `init` changes it, see *Where the state lives* |
| `create-test-database.sql` | Makes the `links_test` database for the tests; PostgreSQL runs it only when its volume is empty |
| `.env.example` | The shape of `.env` and `.env.test`, with no real password. `.env` is a copy of it and `.env.test` is made by hand; neither is committed |
| `check-build-works.sh` | Checks the whole build in one go, in a few minutes: runs the stack in its own Compose project on ports 8765 and 55433, runs the tests, makes a link and follows it, checks it survives `down` and `up` and that `down -v` loses it. Then runs three copies in its own kind cluster, `link-shortener-check`, on port 8766, and checks a link still redirects after a copy is deleted and after one crashes, and that three copies starting together on an empty database all come up. Never touches your own stack, cluster, kubectl context or links. Needs Docker Desktop running, kind and kubectl, and no `.env` |
| `check-aws.sh` | Checks the build in AWS, in about 23 minutes: applies its own copy of `infra/`, named `link-shortener-check`, under its own state key, checks that two nodes are `Ready`, one in each zone, and that a second plan shows no changes, then destroys everything it made and checks nothing is left. Never touches your own cluster, state or kubectl settings. Run only by you, in your own terminal |
| `pyproject.toml` | The project's name, description, Python version, dependencies, the pinned uv version and pytest settings |
| `uv.lock` | The exact version of every package, so every machine installs the same set |
| `.python-version` | Tells uv which Python to use (3.15) |
| `.gitignore` | Keeps the virtual environment, caches, personal settings, the `.env` files, and Terraform's downloads, state, values, saved plan and `infra/backend.hcl` out of git |
| `Dockerfile` | The steps that build the app's container image |
| `.dockerignore` | Keeps the laptop's virtual environment, caches, git history, personal Claude Code settings and the `.env` files out of the image |
| `.claude/settings.json` | Shared Claude Code settings for this project |
| `.claude/skills/explain-plan/SKILL.md` | The skill `/explain-plan`, which plans and explains the plan before you apply it |
| `CLAUDE.md` | My rules for Claude Code when it works on this project |
| `README.md` | This file |

## Run it from nothing

You need Docker Desktop running and uv 0.13.10. Check with:

```
uv --version
```

Make `.env` from `.env.example`, and set `POSTGRES_PASSWORD` to a password of letters and digits only, at least 16 of them. If the laptop already uses port 5432 or 8000, set `DB_PORT` or `APP_PORT` there too:

```
cp .env.example .env
```

Build the app's image and start the app and the database. Compose waits for the database's healthcheck before it starts the app:

```
docker compose up --build
```

Add `-d` to get the terminal back; `docker compose ps` shows what runs and `docker compose logs app` shows the app's output.

Open <http://127.0.0.1:8000/docs> to see both routes and try them in the browser.

In a second terminal, create a link. The answer is its code:

```
curl -X POST http://127.0.0.1:8000/links -H "Content-Type: application/json" -d '{"url": "https://www.python.org/downloads/"}'
```

```
{"code":"aB3x9Z"}
```

Open the short link, using your own code, in the browser at `http://127.0.0.1:8000/aB3x9Z`, or see the redirect with curl:

```
curl -i http://127.0.0.1:8000/aB3x9Z
```

The answer is `307 Temporary Redirect` with `location: https://www.python.org/downloads/`. An unknown code answers `404`.

Stop everything with:

```
docker compose down
```

The links are kept in the `db-data` volume, so after `docker compose up` the same code still redirects. Only `docker compose down -v`, which removes the volume too, loses them.

Look inside the database:

```
docker compose exec db psql -U links -d links -c 'SELECT count(*) FROM links;'
```

## Run three copies on Kubernetes

Compose runs one copy of the app; when it stops, every poster's QR code stops. A local Kubernetes cluster, made with kind, runs three copies behind one Service, beside one PostgreSQL, so the links keep working while a copy dies. Use Compose for developing and testing, and the cluster for running three copies. You need Docker Desktop running, kind v0.33.0 and kubectl 1.37, and `.env` made as above.

Make the cluster, one node running Kubernetes 1.37:

```
kind create cluster --config kind-config.yaml
```

Every `kubectl` command below names this cluster with `--context kind-kind`: `kind-` and the cluster's name, which is `kind`. Without it, kubectl uses whichever cluster was connected last, which may be one in AWS.

Build the app's image and copy it into the cluster. The cluster's node has its own images, separate from Docker Desktop's, so it cannot see one you only built:

```
docker compose build
kind load docker-image link-shortener
```

Make the Secret that holds the database password, from `.env`, in your own terminal:

```
kubectl --context kind-kind create secret generic db --from-env-file=.env
```

It prints only `secret/db created`. Never print the Secret back with `kubectl --context kind-kind get secret db -o yaml` or `kubectl --context kind-kind exec ... -- env` or `-- printenv`: a Secret's values are only base64, an encoding anyone can undo, so those commands show the password. The project's settings deny those commands to Claude. `kubectl --context kind-kind describe secret db` is safe; it shows sizes, not values.

Start the app and the database:

```
kubectl --context kind-kind apply -f k8s/
kubectl --context kind-kind get pods
```

Run `kubectl --context kind-kind get pods` again every few seconds until the three `link-shortener-...` pods and `db-0` all show `1/1 Running`. Each app copy may restart once or twice first: Kubernetes starts them all at once, and a copy that starts before PostgreSQL answers crashes and is restarted. `kubectl --context kind-kind logs <pod> --previous` shows why the last one stopped.

The app answers at <http://localhost:8080>, port 8080 so it can run beside Compose's 8000. Use the same `curl` commands as above, with `localhost:8080`. Look inside the database:

```
kubectl --context kind-kind exec db-0 -- psql -U links -d links -c 'SELECT count(*) FROM links;'
```

**Every code change needs a rebuild and a `kind load`** before new pods run it. Without the `kind load`, a new pod runs the old image the node already has, with no error. After both, delete the app's pods, and the Deployment makes new ones from the new image:

```
docker compose build
kind load docker-image link-shortener
kubectl --context kind-kind delete pod -l app=link-shortener
```

Delete the cluster with:

```
kind delete cluster
```

It deletes the database's volume too, so every link is lost, as with `docker compose down -v`.

## Run it in AWS

Terraform, in `infra/`, makes an empty Kubernetes cluster in `eu-central-1`, on AWS's managed Kubernetes, EKS. The app does not run on it yet: use Compose or the kind cluster for that. It makes 15 resources:

- **The network:** a VPC, two public subnets in two zones, an internet gateway, and a route table joined to both subnets
- **Two IAM roles and their policies:** one lets EKS run the cluster, the other lets the nodes join it, give pods addresses and pull images
- **The cluster,** `link-shortener`, on Kubernetes 1.37
- **A node group:** two `t3.small` machines, the cluster's nodes, which it replaces when one is lost

**It costs about $0.163 an hour at list price**, nearly $4 a day, from `apply` to `destroy`, whether you use it or not: $0.10 for the cluster, and the rest for the two nodes, their public addresses and their disks. The network and the roles cost nothing.

You need Terraform 1.17, the AWS CLI v2 and kubectl 1.37.

**On macOS**, install Terraform with Homebrew, and the AWS CLI from [AWS's install page](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html):

```
brew tap hashicorp/tap
brew install hashicorp/tap/terraform
```

**On Windows**, install both in PowerShell, one command at a time. The second opens an installer window; click through it, and allow it if Windows asks:

```
winget install -e --id Hashicorp.Terraform --source winget
msiexec.exe /i https://awscli.amazonaws.com/AWSCLIV2.msi
```

Then open a **new** terminal window, Git Bash on Windows, because a window that was already open does not find them. Use it for every other command here, and check both answer:

```
terraform version
aws --version
```

Sign in once, in that terminal:

```
aws configure sso
```

It asks for these, and opens your browser to sign in after the scopes:

| It asks for | Answer |
| --- | --- |
| SSO session name | `wbs` |
| SSO start URL | the address your instructor gives you |
| SSO region | `eu-north-1` |
| SSO registration scopes | press Enter |
| Default client Region | `eu-central-1` |
| CLI default output format | press Enter |
| Profile name | `link-shortener` |

Before each session of work:

```
aws sso login --profile link-shortener
export AWS_PROFILE=link-shortener
```

**Before every `init`, `apply` and `destroy`, check who you are**, in that same terminal:

```
aws sts get-caller-identity --query Arn --output text --no-cli-pager
```

It must name the `ce-student` role. `AWS_PROFILE` lives only in the terminal you exported it in: a new terminal, or a new tab, has none, and Terraform then signs in with your default profile, silently, which may be another account where the course's guardrails do not apply. Run the check and the Terraform command one at a time, not pasted together, so you read the answer before Terraform runs.

If the check prints an error, or names any role but `ce-student`, this terminal most often has no `AWS_PROFILE`: run `export AWS_PROFILE=link-shortener` and check again. If it still fails, your sign-in has expired: run `aws sso login --profile link-shortener`. An error that tells you to run `aws login`, such as `aws: [ERROR]: Your session has expired. Please reauthenticate using 'aws login'.`, is about your default profile, not the course's: signing in there fixes nothing here, and lets Terraform work in another account.

### Where the state lives

Terraform records what it made in its state. Yours lives in S3, in the course's state bucket, under the key `<your account ID>/cluster/terraform.tfstate`, not in a file on your laptop: there it outlives the laptop, and at the week's end the instructor's teardown reads it to remove anything you left running. Your account ID is the 12-digit number in the `get-caller-identity` answer.

The `backend "s3" {}` block in `infra/versions.tf` is empty, because a `backend` block takes no variables, and the bucket and key hold account IDs, which are never committed. Its settings come from `infra/backend.hcl`, which git ignores. Write it with the bucket your instructor names and your own account ID:

```
bucket       = "<the bucket your instructor names>"
key          = "<your account ID>/cluster/terraform.tfstate"
region       = "eu-central-1"
use_lockfile = true
```

Write `backend.hcl` before your first `init`, and pass it to every `init`:

```
terraform -chdir=infra init -backend-config=backend.hcl
```

`init` may say it has changed `infra/.terraform.lock.hcl`, for example the first time you run it on Windows in a repo set up on a Mac. It adds your system's checksum for the same provider. Read `git diff infra/.terraform.lock.hcl`: if the `version` line is unchanged and lines were only added, commit the file.

If `init` fails with `StatusCode: 403 ... Forbidden`, you are signed in to the wrong account: check `get-caller-identity`.

**The lock.** `use_lockfile = true` makes Terraform write `terraform.tfstate.tflock` beside the state while a `plan` or `apply` holds it, and remove it afterwards, so two runs never write the state at once. A run that meets the lock stops at once with `Error acquiring the state lock` and `StatusCode: 412 ... api error PreconditionFailed: At least one of the pre-conditions you specified did not hold`, then `Lock Info` saying which operation holds it and who runs it. The 412 means another run holds the lock, not that a permission is missing: wait for that run to finish, and run yours again. Only if a run crashed and left its lock behind, and you have made sure no other run is live, remove it with `terraform -chdir=infra force-unlock <the lock's ID>`.

### Make the cluster

Download the provider, then check and plan:

```
terraform -chdir=infra init -backend-config=backend.hcl
terraform -chdir=infra fmt -check
terraform -chdir=infra validate
terraform -chdir=infra plan -out=tfplan
```

Read the plan: `+` is made, `~` is changed in place, `-` is removed, and `-/+` is removed and made again. From nothing, it ends `Plan: 15 to add, 0 to change, 0 to destroy.`, or `8 to add` if the network is already up. Check it against *The limits* in `CLAUDE.md`, one at a time. `compute_config` and `public_access_cidrs` say `(known after apply)`: that is normal, and means `infra/` does not set them.

Or let Claude read it with you: type `/explain-plan` in Claude Code. It runs the same `plan -out=tfplan`, asking you first, and says in plain words what the plan would make, change, replace and delete. It never applies. Only you start it; Claude never does.

Then make exactly the plan you read, the saved `tfplan`, in your own terminal:

```
terraform -chdir=infra apply tfplan
```

It takes 9 to 12 minutes, most of them for the cluster. The node group comes last and takes about 2; if it is still creating after 5, see *If the nodes don't join*. `terraform -chdir=infra state list` lists what Terraform made.

### Connect kubectl

```
aws eks update-kubeconfig --name link-shortener --alias link-shortener-aws --region eu-central-1
```

This adds the cluster to kubectl's settings under the name `link-shortener-aws`. **Run it again after every `apply` that makes a new cluster**, because a new cluster has a new address, even under the same name. It also makes this cluster kubectl's current one, so every command here names its cluster with `--context`, as the ones for kind do.

See the two nodes, one in each zone:

```
kubectl --context link-shortener-aws get nodes -L topology.kubernetes.io/zone
```

Both say `Ready`. kubectl signs in with your AWS profile, so it needs `AWS_PROFILE` in its terminal too.

### Lose a node

A node is an EC2 instance. List them with their zones:

```
aws ec2 describe-instances --filters Name=tag:eks:cluster-name,Values=link-shortener Name=instance-state-name,Values=running --query 'Reservations[].Instances[].[InstanceId,Placement.AvailabilityZone]' --output text --no-cli-pager
```

Terminate one, in your own terminal, then watch; press Ctrl-C to stop watching:

```
aws ec2 terminate-instances --instance-ids <id> --no-cli-pager
kubectl --context link-shortener-aws get nodes --watch
```

The node turns `NotReady` and goes, and a new one with a new name turns `Ready`. That took 32 seconds in one run and 2 minutes in another, and for part of it the list may show only one node. `terraform -chdir=infra plan` still says `No changes.`, because Terraform tracks the node group, not its machines.

**This replaces the machine, not what was on its disk.** A database kept on a node would be lost with the node, so the cluster does not make the links safe by itself. That needs the database off the machines, which this build does not do yet.

### If the nodes don't join

A node group still creating after 5 minutes most likely has nodes that cannot reach the cluster. Don't wait for the error: it can take over 33 minutes, and `NodeCreationFailure: Instances failed to join the kubernetes cluster` names no cause. Check these in `infra/`, in this order:

1. The route table has a route from `0.0.0.0/0` to the internet gateway, and is associated with both subnets.
2. Both subnets have `map_public_ip_on_launch = true`.
3. The VPC has `enable_dns_support` and `enable_dns_hostnames` both `true`.
4. The nodes' role has its three policies: `AmazonEKSWorkerNodePolicy`, `AmazonEKS_CNI_Policy` and `AmazonEC2ContainerRegistryPullOnly`.

A node's own output may show what it could not reach. Take its ID from the `describe-instances` command above, which works even when `get nodes` lists nothing:

```
aws ec2 get-console-output --instance-id <id> --latest --output text --no-cli-pager
```

Without `--latest` it may show one line for minutes, and without `--no-cli-pager` the CLI opens long output in `less`, which looks stuck; press `q` to leave it.

### Destroy it

Remove everything when you're done. Check who you are, then read what will go:

```
terraform -chdir=infra plan -destroy
```

It ends `Plan: 0 to add, 0 to change, 15 to destroy.` **That is the network too**, not only the cluster. Its output shows your account ID many times, so mask every 12-digit number before you share it. Then, in your own terminal, run this and answer `yes`:

```
terraform -chdir=infra destroy
```

It takes about 11 minutes, most of them for the node group, and ends `Destroy complete! Resources: 15 destroyed.` If it says `Destroy cancelled.`, nothing was removed: run it again.

Then check that nothing is left. The first command prints nothing, the second an empty `clusters` list, and the last two `[]`:

```
terraform -chdir=infra state list
aws eks list-clusters --no-cli-pager
aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId' --no-cli-pager
aws ec2 describe-vpcs --filters Name=is-default,Values=false --query 'Vpcs[].VpcId' --no-cli-pager
```

The third filters by state because a terminated instance is still listed for a while. The fourth leaves out the default VPC, which AWS made and costs nothing. The empty state stays in S3, ready for the next `apply`, which makes the network and the cluster again.

## Run the tests

The tests use the `links_test` database inside the same `db` container. Make `.env.test` with two lines, using `DB_PORT` and the password from `.env`. The password stays out of the address, so a failing test never prints it:

```
DATABASE_URL=postgresql://links@localhost:5432/links_test
PGPASSWORD=<the same password>
```

Start the stack, then run pytest with that file:

```
docker compose up -d
uv run --env-file .env.test pytest
```

Claude runs plain `uv run pytest`, because the project's settings point `UV_ENV_FILE` at `.env.test`.

Test links pile up in `links_test`; that is expected, and `docker compose down -v` clears them along with everything else.

## Check the whole build

You need Docker Desktop running, kind and kubectl; no `.env` is needed. Then:

```
./check-build-works.sh
```

It takes a few minutes. It runs the stack in its own Compose project, `link-shortener-check`, with its own random password, the app on port 8765 and the database on port 55433 (set `CHECK_PORT` or `CHECK_DB_PORT` to change them). It runs the tests, makes a link and follows it, checks that the link survives `down` and `up`, and that `down -v` loses it.

Then it makes its own kind cluster, also called `link-shortener-check`, from a copy of `kind-config.yaml` with the app on port 8766 instead of 8080 (set `CHECK_KIND_PORT` to change it), loads the image into it, makes its own Secret from the same random password, and applies `k8s/`. It waits for three copies and `db-0` to be ready, makes a link and follows it, then checks the link still redirects after it deletes a copy and after it crashes one, and that three copies starting together on an empty database all come up.

Then it removes everything it made. It never touches your own stack, cluster, kubectl context or links: its kubectl and kind commands use a kubeconfig of its own, in a temporary file, so it can run while your stack and your cluster are up. Its last line says `PASS` or `FAIL`, and a `FAIL` says what to fix.

## Check the build in AWS

`check-aws.sh` checks that `infra/` makes a working cluster from nothing, and tears it down cleanly. It applies and destroys on its own, so run it yourself, in your own terminal; Claude never runs it. You need Terraform 1.17, the AWS CLI v2, kubectl 1.37 and `infra/backend.hcl` written as above. It checks the files on your disk, so nothing has to be pushed first.

**It takes about 23 minutes, so start it before 19:00.** In this build's run, `apply` took 9 min 20 s, both nodes were `Ready` 2 seconds later, and `destroy` took 11 min 32 s. At 20:00 each day an automatic check deletes every cluster in your account but the oldest, which would be the check's if your own is up. A failed run can take longer, because it has to clean up.

In the terminal you run it from, sign in, then check who you are, on its own, and read that it names `ce-student`:

```
export AWS_PROFILE=link-shortener
aws sts get-caller-identity --query Arn --output text --no-cli-pager
```

Then run the check, plainly, not piped into anything:

```
./check-aws.sh
```

It checks who it is itself too, and refuses to run under any role but `ce-student`: the course's guardrails bind only that role in your own account, and an `apply` under another profile, such as a default one that signs in to another account, would make the cluster there with nothing in its output to show it.

**It is built to run while your own cluster is up**, and keeps away from it in three ways:

- **Its own names.** It copies `infra/` to a temporary folder, never running Terraform in `infra/` itself, and sets the variable `name` to `link-shortener-check`. That renames the cluster, both roles, the VPC and the `Project` tag. It reads the plan before it applies, and stops if anything in it has another name.
- **Its own state,** `<your account ID>/check/terraform.tfstate`, in the same bucket.
- **Its own kubectl settings,** in a temporary file, so your current cluster stays the current one.

Your account may hold four node-group machines at most. Your two and the check's two make four, so it cannot run beside anything more.

It waits for two nodes to be `Ready`, one in each zone, and checks that a second plan shows no changes. Then it destroys everything and checks that no cluster, node group, instance, VPC, role, network interface or disk of its own is left, and removes its own empty state. EKS makes the nodes, not Terraform, so they don't carry the `Project` tag: the check finds them by EKS's own tag, `eks:cluster-name`. Their disks carry neither tag, so it notes the disks' IDs before it destroys.

**If the node group is still creating after 5 minutes, the check stops waiting and fails**, because a healthy one takes about 2. It prints the end of each node's console output and what to check, as in *If the nodes don't join*, then destroys what it made. If AWS refuses to delete something it is still creating, the check tries again each minute, for up to 45 minutes.

It destroys everything it made however it ends: on a failure, or on Ctrl-C. Press Ctrl-C once only, and wait: Terraform stops cleanly first, then the check destroys. A second Ctrl-C can leave a resource out of the state. If the cleanup cannot finish, it fails saying so; run the check again, which destroys from the same state first.

If the check itself is killed, for example because its terminal was closed or the laptop shut down, its cluster may still be up and costing money: run the check again. A killed run can also leave its lock behind, and the next run then stops with `Error acquiring the state lock`. Make sure no other run of the check is live, then remove the check's own lock, never the one under `cluster/`, and run the check again:

```
aws s3 rm "s3://<the bucket in infra/backend.hcl>/<your account ID>/check/terraform.tfstate.tflock"
```

Its output hides your account ID. Its last line says `PASS` or `FAIL`, and a `FAIL` says what to fix.
