# Saalwerk link shortener

A FastAPI link shortener for Saalwerk. `POST /links` takes a long address and answers a short code; `GET /{code}` redirects to that address. Links live in PostgreSQL, run beside the app with Docker Compose, so they survive `docker compose down`; only `docker compose down -v` loses them.

## Rules

- **Synchronous code.** Routes are plain `def`, never `async def`. The startup `lifespan` is the one `async def`, because FastAPI accepts no other kind.
- **Secrets stay out of sight.** The database password lives only in `.env` and `.env.test`. They are never committed, read or printed, and never run `docker compose config`, because it prints the password. The cluster's Secret `db` is made from `.env` in my own terminal, with `kubectl --context kind-kind create secret generic db --from-env-file=.env`; never make it yourself, and never write a Secret file. Never run `kubectl --context … get secret … -o yaml` or `-o json`, or `kubectl --context … exec … -- env` or `-- printenv`: base64 is an encoding, not encryption, so they print the password, and my settings deny those commands too. `kubectl --context kind-kind describe secret db` is safe; it prints sizes only.
- **Claude plans, I apply.** Never run `terraform apply`, `destroy`, `state rm`, `state push` or `force-unlock`, `aws configure export-credentials`, `aws ec2 terminate-instances`, `aws eks delete-cluster`, `delete-nodegroup`, `update-nodegroup-config` or `get-token` (it prints a key to the cluster), `aws autoscaling terminate-instance-in-auto-scaling-group`, or `check-aws.sh`; my settings deny them. I run them in my own terminal, `apply` and `destroy` only after reading the plan. Before every `apply` I run `/explain-plan` and read its answer; I start it, never you.
- **Every kubectl command names its cluster**, straight after `kubectl`: `--context link-shortener-aws` for AWS, or `--context kind-<name>` for the laptop, which is `kind-kind` for the cluster `kind-config.yaml` makes. `aws eks update-kubeconfig` and kind both change the current one, so a command that names none can reach the wrong cluster.
- **Use `uv`, never `pip`.** Add a package with `uv add`, run anything on the laptop with `uv run`.
- **Compose for developing and testing, the kind cluster for running three copies.** Never `uv run uvicorn` or `fastapi dev`: a third way to run it would need a third `DATABASE_URL`.
- **I write the test cases; you write the code that passes them.** Don't add, remove or weaken a test without asking me.
- **Tests:** pytest with plain `assert` and FastAPI's `TestClient`. No mocking, no `dependency_overrides`.
- **Show evidence.** Run `uv run pytest` and show me the command and its output before you say something is done. My project settings point it at `.env.test` through `UV_ENV_FILE`; never add `--env-file`, which the settings refuse.
- **Plan before code**, in plan mode, and keep each change small: one branch and one pull request per change.
- **The container starts the app with `/app/.venv/bin/uvicorn` and `--host 0.0.0.0`, never `uv run`.** As the non-root user, `uv run` tries to install the dev dependencies into the root-owned `.venv` and fails; without `0.0.0.0`, the laptop can't reach the app.

## The limits

- **Build only the network, the two IAM roles with their policies, the cluster and its node group.** Claude often adds more than you asked for, and each extra is one more thing to pay for or explain. If the plan shows anything else, ask Claude why it's there, then have it taken out.
- **Use the `aws` provider only, and no modules.** A module is ready-made Terraform that someone else wrote. The best-known EKS module also needs the `tls` and `time` providers, and the teardown that clears your account can only destroy what the `aws` provider made.
- **Make two public subnets, in two different Availability Zones, and have each one give its machines a public address.** EKS asks for two zones. Your nodes reach EKS over the internet, so a node with no public address never joins the cluster. The setting is `map_public_ip_on_launch`.
- **Turn on both DNS support and DNS hostnames in the VPC.** Without them, the nodes can't register with the cluster.
- **Make no NAT gateway.** A NAT gateway lets machines in a private subnet reach the internet, and you have no private subnets. It costs more than one of your nodes, and an automatic check deletes every NAT gateway in your account at 20:00 each day.
- **Make one node group of on-demand `t3.small` machines, with its minimum, desired and maximum size all set to 2.** Your account may hold four node-group machines at most, counted by the maximum size. It refuses spot machines, which are cheaper ones that AWS can take back at any time.
- **Don't use EKS Auto Mode.** It chooses and starts machines by itself, so your plan wouldn't show them.
- **Leave the cluster's public endpoint open, with no list of allowed addresses.** The endpoint is the address where `kubectl` and the nodes reach the cluster. You allowed only `my_ip` to reach the app on your instance, but the same rule here would shut out your nodes. Anyone who reaches the endpoint still needs an AWS sign-in to get in.
- **Use Kubernetes 1.37, and set the cluster's support type to `STANDARD`.** 1.37 is the version your kind cluster runs. Without that support type, the cluster moves to extended support when its version gets old, and then costs $0.60 an hour instead of $0.10.
- **Give every variable a default.** Later, GitHub will run `plan` for you, and nobody is there to type a value.

## Running it

- App and database: `docker compose up -d --build`; stop with `docker compose down` (keeps the links) or `docker compose down -v` (loses them)
- Tests: `docker compose up -d` first, then `uv run pytest`, which my settings point at `.env.test` through `UV_ENV_FILE`; never add `--env-file`, which the settings refuse
- Look inside the database: `docker compose exec db psql -U links -d links`
- Logs: `docker compose logs app` or `docker compose logs db`
- Three copies on the cluster, at `http://localhost:8080`: `kind create cluster --config kind-config.yaml`, then `docker compose build` and `kind load docker-image link-shortener`, then I make the Secret, then `kubectl --context kind-kind apply -f k8s/`. Every code change needs the build and the `kind load` again, then `kubectl --context kind-kind delete pod -l app=link-shortener`; delete the whole cluster, and every link, with `kind delete cluster`
- On the laptop's cluster: `kubectl --context kind-kind get pods`, `kubectl --context kind-kind describe pod <pod>`, `kubectl --context kind-kind logs <pod>` (add `--previous` for the copy that crashed)
- Look inside that cluster's database: `kubectl --context kind-kind exec db-0 -- psql -U links -d links`
- `./check-aws.sh` checks the build in AWS, in about 20 minutes: it applies its own copy of `infra/`, named `link-shortener-check`, sees two nodes `Ready`, destroys it all and checks nothing is left. I run it in my own terminal, never you, because it applies and destroys; you may read, edit and lint it with `shellcheck check-aws.sh`
- The network and cluster in AWS, from `infra/`, after I've run `aws sso login` and exported `AWS_PROFILE=link-shortener`. The state lives in S3, in the course's state bucket, set by `infra/backend.hcl`; that file holds account IDs, so its values are never printed, copied or committed. Claude may run these, each asking me first: `terraform -chdir=infra init -backend-config=backend.hcl` (never `-migrate-state`, `-reconfigure` or `-force-copy`), `fmt`, `validate`, `plan -out=tfplan`, `output`, `state list` and `state show`; and `aws ec2 get-console-output --instance-id <id> --latest --output text --no-cli-pager` to see why a node has not joined the cluster
- Connect kubectl to that cluster: I run `aws eks update-kubeconfig --name link-shortener --alias link-shortener-aws --region eu-central-1` in my own terminal, again after every `apply` that makes a new cluster. Then `kubectl --context link-shortener-aws get nodes` lists two nodes, both `Ready`
- `/explain-plan` runs `terraform -chdir=infra plan -out=tfplan`, asking me first, and explains what it would make, change, replace and delete, and which changes lose links; it never applies
