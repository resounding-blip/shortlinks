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
| `infra/` | The Terraform that runs the app on one EC2 instance in AWS: the provider and versions, three variables, the machine image, a security group, the instance, its address as an output, and `user-data.sh`, the script the instance runs at its first boot |
| `infra/.terraform.lock.hcl` | The exact AWS provider version and its checksums, written by `terraform init`, so every machine uses the same provider |
| `create-test-database.sql` | Makes the `links_test` database for the tests; PostgreSQL runs it only when its volume is empty |
| `.env.example` | The shape of `.env` and `.env.test`, with no real password. `.env` is a copy of it and `.env.test` is made by hand; neither is committed |
| `check-build-works.sh` | Checks the whole build in one go, in a few minutes: runs the stack in its own Compose project on ports 8765 and 55433, runs the tests, makes a link and follows it, checks it survives `down` and `up` and that `down -v` loses it. Then runs three copies in its own kind cluster, `link-shortener-check`, on port 8766, and checks a link still redirects after a copy is deleted and after one crashes, and that three copies starting together on an empty database all come up. Never touches your own stack, cluster, kubectl context or links. Needs Docker Desktop running, kind and kubectl, and no `.env` |
| `pyproject.toml` | The project's name, description, Python version, dependencies, the pinned uv version and pytest settings |
| `uv.lock` | The exact version of every package, so every machine installs the same set |
| `.python-version` | Tells uv which Python to use (3.15) |
| `.gitignore` | Keeps the virtual environment, caches, personal settings, the `.env` files, and Terraform's downloads, state, values and saved plan out of git |
| `Dockerfile` | The steps that build the app's container image |
| `.dockerignore` | Keeps the laptop's virtual environment, caches, git history, personal Claude Code settings and the `.env` files out of the image |
| `.claude/settings.json` | Shared Claude Code settings for this project |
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

Build the app's image and copy it into the cluster. The cluster's node has its own images, separate from Docker Desktop's, so it cannot see one you only built:

```
docker compose build
kind load docker-image link-shortener
```

Make the Secret that holds the database password, from `.env`, in your own terminal:

```
kubectl create secret generic db --from-env-file=.env
```

It prints only `secret/db created`. Never print the Secret back with `kubectl get secret db -o yaml` or `kubectl exec ... -- env`: a Secret's values are only base64, an encoding anyone can undo, so those commands show the password. The project's settings deny those commands to Claude. `kubectl describe secret db` is safe; it shows sizes, not values.

Start the app and the database:

```
kubectl apply -f k8s/
kubectl get pods
```

Run `kubectl get pods` again every few seconds until the three `link-shortener-...` pods and `db-0` all show `1/1 Running`. Each app copy may restart once or twice first: Kubernetes starts them all at once, and a copy that starts before PostgreSQL answers crashes and is restarted. `kubectl logs <pod> --previous` shows why the last one stopped.

The app answers at <http://localhost:8080>, port 8080 so it can run beside Compose's 8000. Use the same `curl` commands as above, with `localhost:8080`. Look inside the database:

```
kubectl exec db-0 -- psql -U links -d links -c 'SELECT count(*) FROM links;'
```

**Every code change needs a rebuild and a `kind load`** before new pods run it. Without the `kind load`, a new pod runs the old image the node already has, with no error. After both, delete the app's pods, and the Deployment makes new ones from the new image:

```
docker compose build
kind load docker-image link-shortener
kubectl delete pod -l app=link-shortener
```

Delete the cluster with:

```
kind delete cluster
```

It deletes the database's volume too, so every link is lost, as with `docker compose down -v`.

## Run it in AWS

Terraform, in `infra/`, makes one EC2 instance, a `t4g.small` in `eu-central-1`, and a security group that lets only your own address reach port 8000. At its first boot the instance installs Docker and git, clones your app's repo at the tag you name, makes its own database password in `.env` and runs `docker compose up -d --build`. The password never leaves the instance: it is in no Terraform file, variable or state. You need Terraform 1.17 and the AWS CLI v2.

Sign in once, with `aws configure sso`: name the profile `link-shortener`, with SSO region `eu-north-1` and default region `eu-central-1`. Before each session of work:

```
aws sso login --profile link-shortener
export AWS_PROFILE=link-shortener
```

Write `infra/terraform.tfvars`, which git ignores: your address with `/32` (from `curl -s https://checkip.amazonaws.com`), your own public app repo, and the tag to run:

```
my_ip    = "203.0.113.7/32"
repo_url = "https://github.com/<you>/link-shortener.git"
git_ref  = "week-04"
```

Download the provider, then check and plan:

```
terraform -chdir=infra init
terraform -chdir=infra fmt -check
terraform -chdir=infra validate
terraform -chdir=infra plan -out=tfplan
```

Read the plan: `+` is made, `~` is changed in place, `-` is removed, and `-/+` is removed and made again. The first plan ends `Plan: 2 to add, 0 to change, 0 to destroy.` Then make exactly that plan, in your own terminal:

```
terraform -chdir=infra apply tfplan
```

It prints the address, and `terraform -chdir=infra output` prints it again. Open `<address>/docs`; it answers about two or three minutes after `apply`, once the startup script has installed everything and built the image. Use the same `curl` commands as above, with that address.

If it never answers, read the startup script's output, with no SSH:

```
aws ec2 get-console-output --instance-id <id> --latest --output text
```

`terraform -chdir=infra state list` lists what Terraform made, and `terraform -chdir=infra state show aws_instance.app` shows the instance, its ID among it.

**A new `git_ref` replaces the instance**: the plan shows `-/+` and `# forces replacement`, and the new instance starts with an empty database, so every link is lost. Remove everything when you're done, after reading its plan:

```
terraform -chdir=infra destroy
```

It deletes the instance and its database, so every link is lost. An instance left running costs money.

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
