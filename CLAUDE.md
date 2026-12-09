# Saalwerk link shortener

A FastAPI link shortener for Saalwerk. `POST /links` takes a long address and answers a short code; `GET /{code}` redirects to that address. Links live in PostgreSQL, run beside the app with Docker Compose, so they survive `docker compose down`; only `docker compose down -v` loses them.

## Rules

- **Synchronous code.** Routes are plain `def`, never `async def`. The startup `lifespan` is the one `async def`, because FastAPI accepts no other kind.
- **Secrets stay out of sight.** The database password lives only in `.env` and `.env.test`. They are never committed, read or printed, and never run `docker compose config`, because it prints the password. The cluster's Secret `db` is made from `.env` in my own terminal, with `kubectl create secret generic db --from-env-file=.env`; never make it yourself, and never write a Secret file. Never run `kubectl get secret … -o yaml` or `-o json`, or `kubectl exec … -- env`: base64 is an encoding, not encryption, so they print the password, and my settings deny those commands too. `kubectl describe secret db` is safe; it prints sizes only. The EC2 instance's password is made on the instance by its startup script and lives only in that instance's `.env`; never print it, and never add `set -x` to `infra/user-data.sh`, which would print it to the console output.
- **Claude plans, I apply.** Never run `terraform apply`, `destroy`, `state rm`, `state push` or `force-unlock`, `aws configure export-credentials`, `aws ec2 terminate-instances` or `check-aws.sh`; my settings deny them. I run them in my own terminal, `apply` and `destroy` only after reading the plan. Before every `apply` I run `/explain-plan` and read its answer; I start it, never you.
- **Use `uv`, never `pip`.** Add a package with `uv add`, run anything on the laptop with `uv run`.
- **Compose for developing and testing, the kind cluster for running three copies.** Never `uv run uvicorn` or `fastapi dev`: a third way to run it would need a third `DATABASE_URL`.
- **I write the test cases; you write the code that passes them.** Don't add, remove or weaken a test without asking me.
- **Tests:** pytest with plain `assert` and FastAPI's `TestClient`. No mocking, no `dependency_overrides`.
- **Show evidence.** Run `uv run pytest` and show me the command and its output before you say something is done. My project settings point it at `.env.test` through `UV_ENV_FILE`; never add `--env-file`, which the settings refuse.
- **Plan before code**, in plan mode, and keep each change small: one branch and one pull request per change.
- **The container starts the app with `/app/.venv/bin/uvicorn` and `--host 0.0.0.0`, never `uv run`.** As the non-root user, `uv run` tries to install the dev dependencies into the root-owned `.venv` and fails; without `0.0.0.0`, the laptop can't reach the app.

## Running it

- App and database: `docker compose up -d --build`; stop with `docker compose down` (keeps the links) or `docker compose down -v` (loses them)
- Tests: `docker compose up -d` first, then `uv run pytest`, which my settings point at `.env.test` through `UV_ENV_FILE`; never add `--env-file`, which the settings refuse
- Look inside the database: `docker compose exec db psql -U links -d links`
- Logs: `docker compose logs app` or `docker compose logs db`
- Three copies on the cluster, at `http://localhost:8080`: `kind create cluster --config kind-config.yaml`, then `docker compose build` and `kind load docker-image link-shortener`, then I make the Secret, then `kubectl apply -f k8s/`. Every code change needs the build and the `kind load` again, then `kubectl delete pod -l app=link-shortener`; delete the whole cluster, and every link, with `kind delete cluster`
- On the cluster: `kubectl get pods`, `kubectl describe pod <pod>`, `kubectl logs <pod>` (add `--previous` for the copy that crashed)
- Look inside the cluster's database: `kubectl exec db-0 -- psql -U links -d links`
- `./check-aws.sh` checks the build in AWS; I run it in my own terminal, never you, because it applies and destroys; you may read, edit and lint it with `shellcheck check-aws.sh`
- One instance in AWS, from `infra/`, after I've run `aws sso login` and exported `AWS_PROFILE=link-shortener`. The state lives in S3, in the course's state bucket, set by `infra/backend.hcl`; that file holds account IDs, so its values are never printed, copied or committed. Claude may run these, each asking me first: `terraform -chdir=infra init -backend-config=backend.hcl` (never `-migrate-state`, `-reconfigure` or `-force-copy`), `fmt`, `validate`, `plan -out=tfplan`, `output`, `state list` and `state show`; and `aws ec2 get-console-output --instance-id <id> --latest --output text --no-cli-pager` to see the startup script's output
- `/explain-plan` runs `terraform -chdir=infra plan -out=tfplan`, asking me first, and explains what it would make, change, replace and delete, and which changes lose links; it never applies
