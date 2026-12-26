# TaskBoard-Infra: End-to-End Guide

How the [TaskBoard](https://github.com/parth-cr/TaskBoard) app goes from a commit to two load-balanced servers: every step,
what it does, how to check it, and what went wrong along the way.

For a short overview, see the [README](../README.md).

The output shown here comes from real runs on 23–26 December 2026, shortened where marked with `...`.

**Placeholders used below**

| Placeholder | Meaning |
|---|---|
| `<tag>` | An image version, such as `git-95c3aa4-b11` |
| `git-xxxxxxx-bN` | Built by Jenkins: first 7 characters of the commit, then the build number |
| `dev-YYYYMMDD-HHMMSS` | Built from your local folder by `./dev deploy` |

**Contents**

1. [Current status](#1-current-status)
2. [How it works](#2-how-it-works)
3. [Prepare your machine](#3-prepare-your-machine)
4. [Check the code](#4-check-the-code)
5. [Create the infrastructure with Terraform](#5-create-the-infrastructure-with-terraform)
6. [Configure and deploy with Ansible](#6-configure-and-deploy-with-ansible)
7. [Verify the deployment](#7-verify-the-deployment)
8. [Start Jenkins and SonarQube](#8-start-jenkins-and-sonarqube)
9. [Run the pipeline](#9-run-the-pipeline)
10. [Automatic builds and Slack alerts](#10-automatic-builds-and-slack-alerts)
11. [Prove the security gates work](#11-prove-the-security-gates-work)
12. [Break it on purpose](#12-break-it-on-purpose)
13. [Day-to-day operations](#13-day-to-day-operations)
14. [Problems we hit and how we fixed them](#14-problems-we-hit-and-how-we-fixed-them)
15. [Security](#15-security)
16. [The AWS version](#16-the-aws-version)
17. [Clean up](#17-clean-up)

---

## 1. Current status

As of 26 December 2026:

| Part | Status |
|---|---|
| Local infrastructure with Terraform | Done |
| Server configuration and rolling deploys with Ansible | Done |
| Jenkins pipeline with SonarQube and Trivy gates | Done, both gates have blocked a real run |
| Automatic rollback | Done, tested with a broken release |
| Automatic builds and Slack alerts | Done |
| Deleting everything with `./dev down` and rebuilding | Command written, **full cycle not tested yet** |
| AWS environments | Written and tested against a fake AWS, **never run on a real account** |

**Measured results**

| Measurement | Result |
|---|---|
| Pipeline, checkout to live on both servers | about 2 min 15 s |
| `./dev deploy` with servers already set up | 74 s |
| Rolling back to an older version by hand | 57 s |
| Second Ansible run with the same version | `changed=0` on both servers |
| Requests that succeeded during a broken release | 213 of 213, and 271 of 272 in an earlier run |

---

## 2. How it works

### From commit to production

```mermaid
flowchart TD
    A[Push to main on TaskBoard] --> B[Jenkins checks GitHub every 5 minutes]
    B --> C[Lint and unit tests]
    C --> D{SonarQube quality gate}
    D -->|pass| E{Trivy: dependencies and secrets}
    E -->|pass| F[Build images]
    F --> G{Trivy: image scan}
    G -->|pass| H[Push to the registry]
    H --> I[Ansible: update server 1, check it, then server 2]
    I --> J[Smoke test through the load balancer]
    J --> K[Slack: deployed]
    D -->|fail| X[Stop, Slack: failed stage]
    E -->|fail| X
    G -->|fail| X
    I -->|unhealthy| R[Roll back that server] --> X
```

If any other stage fails, the pipeline also stops there and reports it to Slack.

### The running system

```mermaid
flowchart LR
    U[Browser] -->|localhost:8088| LB[Load balancer<br/>taskboard-alb]
    LB --> S1
    LB --> S2
    subgraph S1[Server 1: taskboard-app-1]
        P1[proxy] --> F1[frontend]
        P1 --> B1[backend]
    end
    subgraph S2[Server 2: taskboard-app-2]
        P2[proxy] --> F2[frontend]
        P2 --> B2[backend]
    end
    B1 --> DB[(PostgreSQL<br/>taskboard-rds)]
    B2 --> DB
    REG[Registry<br/>taskboard-registry] -.images.-> S1
    REG -.images.-> S2
```

### Who does what

| Tool | Its job | Its files |
|---|---|---|
| Terraform | Creates the machines, network, database and registry | `terraform/` |
| Ansible | Sets up the machines and deploys the app onto them | `ansible/` |
| Jenkins | Runs every step in order for each commit | `Jenkinsfile`, `cicd/` |
| SonarQube | Finds bugs and unsafe code in the source | `cicd/compose.yml` |
| Trivy | Finds known vulnerabilities in dependencies, images and infrastructure code | runs from the toolbox |

In short: **Terraform builds the house, Ansible furnishes it, and Jenkins delivers each new version.**

### Why containers can stand in for AWS

Each "server" is a container that runs systemd, like a small Ubuntu machine. It starts with no Docker and no app, so Ansible has
the same work to do as on a new EC2 instance. The same Ansible roles are used for both.

---

## 3. Prepare your machine

You need WSL2 with Ubuntu, Docker with Compose inside it, about 4 GB of free memory and 15 GB of disk.

Put the two projects next to each other:

```
devops/
├── project-1-docker-cicd/      # TaskBoard, the app
└── project-2-iac-devsecops/    # this repo
```

To use another location for the app, set `APP_SRC=/path/to/it`.

Open Ubuntu in this folder and **keep the window open while you work**. WSL shuts down when no window is open, and every
container stops with it.

```bash
docker version       # shows both a Client and a Server section
./dev help           # lists every command
```

Terraform, Ansible, TFLint, Trivy and the AWS CLI do not need installing. They are in a toolbox image, which the first command
builds (about 4 minutes).

---

## 4. Check the code

```bash
./dev check
```

This runs five checks at the same time and needs no AWS account:

| Check | What it does |
|---|---|
| format | `terraform fmt`: consistent layout |
| lint | TFLint: mistakes and unused code |
| security | Trivy: unsafe settings in Terraform and Dockerfiles |
| ansible | ansible-lint: Ansible mistakes and bad practice |
| terraform | Validates every environment, then tests the AWS stack against a **fake** AWS |

```
>>> format: passed
>>> lint: passed
>>> security: passed
>>> ansible: passed
>>> terraform: passed
...
Success! 3 passed, 0 failed.
```

The three Terraform tests confirm that `dev` creates no paid NAT gateway, that `prod` keeps its servers private and switches to
HTTPS when it has a certificate, and that an unknown environment name is refused.

GitHub Actions runs the same command on every push and pull request (`.github/workflows/checks.yml`), and it passes.

---

## 5. Create the infrastructure with Terraform

```bash
./dev up
```

This runs `terraform init` and `terraform apply` in `terraform/envs/local`. It creates:

| Container | Stands in for | Address |
|---|---|---|
| `taskboard-alb` | Load balancer | `localhost:8088` |
| `taskboard-app-1`, `taskboard-app-2` | EC2 servers | 10.77.0.20 and 10.77.0.21 |
| `taskboard-rds` | RDS database | 10.77.0.10 |
| `taskboard-registry` | ECR | `localhost:5001` |

Terraform also generates the database password and writes `ansible/inventory/local.generated.yml`, which tells Ansible where the
servers are. That file is git-ignored because it contains the password.

**Check it:** run the command again. Terraform compares the real state with the code and finds nothing to do:

```
No changes. Your infrastructure matches the configuration.
Apply complete! Resources: 0 added, 0 changed, 0 destroyed.
```

At this point http://localhost:8088 returns an error. That is expected: the servers are still empty.

---

## 6. Configure and deploy with Ansible

```bash
./dev deploy
```

1. **Build:** makes the backend and frontend images from your local TaskBoard folder, using the hardened Dockerfiles in `app/`.
2. **Push:** stores them in the registry with a tag such as `dev-20261226-051108`.
3. **Configure and deploy:** runs `ansible/site.yml`.

| Role | What it does |
|---|---|
| `common` | Installs base packages, creates a deploy user, hardens SSH, turns on the firewall and fail2ban |
| `docker` | Installs Docker from its official repository and configures it |
| `app` | Writes the settings, starts the containers, checks health, rolls back on failure |

`common` and `docker` run on both servers at once. `app` runs on **one server at a time**, so the other keeps serving users.

On each server, the `app` role:

1. remembers the version that is running now
2. starts the new version and waits until its containers are healthy
3. checks that `/api/version` returns the new version and that `/api/health` can reach the database
4. records the version, or puts the old one back and stops the deployment

```
taskboard-app-1 : ok=25  changed=4  unreachable=0  failed=0
taskboard-app-2 : ok=25  changed=4  unreachable=0  failed=0
Open http://localhost:8088
```

The first deployment takes about 3 to 4 minutes because it installs Docker on both servers.

**Check idempotency:** deploy the same tag again. Nothing should change:

```bash
./dev deploy <tag>
```

```
taskboard-app-1 : ok=25  changed=0  ...
taskboard-app-2 : ok=25  changed=0  ...
```

---

## 7. Verify the deployment

Open http://localhost:8088 and add a task. Then check from the terminal.

**Both servers take turns:**

```bash
for i in 1 2 3 4; do curl -si localhost:8088/api/version | grep -i x-served-by; done
```

```
X-Served-By: 10.77.0.20:80
X-Served-By: 10.77.0.21:80
X-Served-By: 10.77.0.20:80
X-Served-By: 10.77.0.21:80
```

**The app and database are healthy, and the right version is live:**

```bash
curl localhost:8088/api/health       # {"status":"ok","db":"up"}
curl localhost:8088/api/version      # {"version":"git-95c3aa4-b11"}
```

**The API can create, update and delete:**

```bash
curl -X POST -H 'Content-Type: application/json' -d '{"title":"test"}' localhost:8088/api/tasks
curl -X PATCH -H 'Content-Type: application/json' -d '{"completed":true}' localhost:8088/api/tasks/<id>
curl -X DELETE localhost:8088/api/tasks/<id>
```

**Look inside a server:**

```bash
docker exec -it taskboard-app-1 bash
docker ps                                # proxy, frontend and backend
cat /opt/taskboard/deployed_tag          # the version Ansible recorded
ufw status                               # only ports 22 and 80 are allowed
docker exec taskboard-backend-1 id       # uid=1000(node): not root
docker exec taskboard-frontend-1 id      # uid=101(nginx): not root
exit
```

---

## 8. Start Jenkins and SonarQube

```bash
./dev cicd-up
```

The script:

1. creates passwords in `cicd/.env`, or keeps the ones already there
2. starts SonarQube with its own PostgreSQL database
3. replaces SonarQube's default password on a new installation
4. creates a scan token if there is none, or if the old one no longer works
5. starts Jenkins, which configures itself from `cicd/jenkins/casc.yaml`: its user, credentials and job

| Service | Address | User | Password in `cicd/.env` |
|---|---|---|---|
| Jenkins | http://localhost:8081 | `admin` | `JENKINS_ADMIN_PASSWORD` |
| SonarQube | http://localhost:9000 | `admin` | `SONAR_ADMIN_PASSWORD` |

The first start takes several minutes because Jenkins downloads its plugins. Later starts take about 30 seconds.

---

## 9. Run the pipeline

In Jenkins, open **taskboard** → **Build with Parameters** → **Build**.

| Stage | What happens | It stops when | Time |
|---|---|---|---|
| Checkout | Gets the code from GitHub | the repository or branch is missing | 3 s |
| Lint and unit tests | ESLint on both parts, Jest on the backend | a rule or a test fails | 13 s |
| SonarQube quality gate | Scans the source and waits for the verdict | new code breaks the gate | 30 s |
| Dependency and secret scan | Trivy checks the lockfiles and looks for leaked secrets | a fixable HIGH or CRITICAL problem, or a secret | 1 s |
| Build images | Builds both images with fresh security patches | the build fails | 10 s |
| Image scan | Trivy checks the finished images | a fixable HIGH or CRITICAL vulnerability | 7 s |
| Push | Stores the images in the registry | the registry is unreachable | under 1 s |
| Deploy with Ansible | Updates one server at a time | a server is unhealthy; it is rolled back | 66 s |
| Smoke test | Asks the load balancer for the version and the tasks | the wrong version answers | under 1 s |

Times are from build 11. The first run is slower because the caches are empty.

**Why this order?** The quick, cheap checks come first, so a mistake is found in seconds. Images are scanned **before** they are
pushed, so a vulnerable image never reaches the registry.

---

## 10. Automatic builds and Slack alerts

### Automatic builds

After the first successful run, Jenkins checks GitHub every 5 minutes. When there is a new commit on `main`, it starts a build,
and the build page says **Started by an SCM change**.

A GitHub webhook would be instant, but GitHub cannot reach a Jenkins that runs on a laptop.

### Slack alerts

1. At [api.slack.com/apps](https://api.slack.com/apps), choose **Create New App** → **From scratch** and pick your workspace.
2. Open **Incoming Webhooks**, turn it on, and add a webhook for your channel.
3. Add the URL to `cicd/.env`:
   ```
   SLACK_WEBHOOK_URL='https://hooks.slack.com/services/...'
   ```
4. Run `./dev cicd-up`.

Each run then sends the deployed version, or the name of the stage that failed. If Slack is down, the build still succeeds.

---

## 11. Prove the security gates work

A gate that has never blocked anything proves nothing, so each one was tested.

### SonarQube blocked unsafe code

A test file ran user input as code with `eval`. It passed lint and every unit test, but build 7 stopped at the quality gate:

```
QUALITY GATE STATUS: FAILED
new_violations: 3 (limit 0)
  CRITICAL  Make sure that this dynamic injection or execution of code is safe.
```

Nothing was built or deployed, and Slack received the alert.

**What it missed:** the same file also passed user input to a shell command, and the free edition did not report it. It also did
not enforce its 80% coverage rule, because it skips that rule for very small changes. A passing gate lowers the risk; it does not
prove that code is safe.

### Trivy blocked a vulnerable image

Build 2 stopped at the image scan: the Nginx base image had 4 critical and 2 high vulnerabilities. The fix was to move to a
patched Nginx release.

### Lint blocked a careless commit

Build 4 had an unused variable. It stopped after 17 seconds in the test stage.

---

## 12. Break it on purpose

Run these from the project folder.

### One server goes down

```bash
docker stop taskboard-app-1
for i in 1 2 3 4 5 6; do curl -s -o /dev/null -w '%{http_code} ' localhost:8088/api/tasks; done
```

```
200 200 200 200 200 200
```

The load balancer sends everything to server 2. Users notice nothing.

### Someone deletes the load balancer

```bash
docker rm -f taskboard-alb       # the site is now down
./dev up
```

```
Plan: 1 to add, 1 to change, 0 to destroy.
```

Terraform recreates the load balancer and starts the server stopped in the previous test. It leaves everything else alone.

### A broken version is released

A backend that exits immediately was deployed while requests were sent several times a second:

```
broken failed on taskboard-app-1. Rolled back to git-95c3aa4-b11
taskboard-app-1 : ... failed=1  rescued=1
taskboard-app-2 : ... changed=0  failed=0
```

- Server 1 was rolled back automatically.
- Server 2 was never touched, because the deployment stops at the first failure.
- All 213 requests succeeded. In an earlier run, 1 of 272 timed out, so expect "almost no" downtime rather than none.

### Roll back by hand

```bash
./dev deploy git-95c3aa4-b10
```

The images are already in the registry, so nothing is rebuilt. It took 57 seconds.

---

## 13. Day-to-day operations

| Task | Command |
|---|---|
| Bring everything back after a restart | Open Ubuntu, then `./dev up` |
| See what is running | `docker ps` |
| Backend logs on a server | `docker exec taskboard-app-1 docker logs --tail 50 taskboard-backend-1` |
| Jenkins or SonarQube logs | `docker logs --tail 50 taskboard-jenkins` (or `taskboard-sonarqube`) |
| Deploy your local code | `./dev deploy` |
| Deploy or roll back to a version | `./dev deploy <tag>` |
| List versions in the registry | `curl localhost:5001/v2/taskboard-backend/tags/list` |
| Apply a change to the `Jenkinsfile` | `docker restart taskboard-jenkins` |
| Free memory | `./dev cicd-down` stops Jenkins and SonarQube and keeps their data |

**Change the passwords or token:**

- **Jenkins:** change `JENKINS_ADMIN_PASSWORD` in `cicd/.env`.
- **SonarQube password:** change it in SonarQube (My Account → Security), then put the same value in `SONAR_ADMIN_PASSWORD`.
- **SonarQube token:** revoke it on the same page. A new one is created for you.

Then run `./dev cicd-up`.

---

## 14. Problems we hit and how we fixed them

| Symptom | Cause | Fix |
|---|---|---|
| Image pulls: `incorrect username or password` | An outdated Docker Hub login was saved | `docker login` again |
| Ansible: `python3-debian is not installed` | A module needs that package on the server | Added it to the `common` role |
| `failed to convert whiteout file` on the servers | Current Docker keeps images in `/var/lib/containerd`, which was not on a volume | Gave that folder its own volume |
| Backend: `getaddrinfo ENOTFOUND taskboard-rds` | Containers inside the server containers cannot use the outer network's names | Gave the lab machines fixed addresses |
| Terraform wanted to rebuild the network every time | Docker filled in a gateway that the code did not mention | Set the gateway in the code |
| A deployment to zero servers reported success | Ansible does not treat an empty inventory as an error | Added a check that stops the deployment |
| First pipeline run: `repository '' does not exist` | A new job's parameters did not reach the shell step | Defined the parameters with the job in `casc.yaml` |
| Jenkins did not notice a new commit | It watches the repository of the last **successful** build, and there was none yet | Ran one successful build first |
| Nothing answered on `localhost:9000` | WSL had shut down and stopped every container | Keep an Ubuntu window open |
| SonarQube kept restarting: `File corrupted` | Its built-in database was damaged by the sudden shutdown | Moved it to PostgreSQL, then force-stopped it to confirm that it recovers |
| Deployment: server `UNREACHABLE` | The server containers sometimes fail to start with WSL | The pipeline now starts stopped servers first |

**Lessons**

- **Success messages can be wrong.** The deployment to zero servers was only noticed because the site was checked as well.
- **Test the failure, not just the success.** The rollback and the gates are only trustworthy because they were made to fire.
- **Read the real error before fixing.** The first pipeline failure looked like a Git permission problem. The log showed an empty
  address.
- **Restart everything at least once.** Several of these problems only appeared after WSL restarted.

---

## 15. Security

**In place**

- Code, dependencies, images and infrastructure code are scanned
- App containers run without root, extra privileges or the ability to gain them
- Passwords are generated, never committed, and masked in Jenkins logs
- Every port listens on `127.0.0.1` only
- Servers have a firewall, fail2ban and password-free SSH settings

**Where the secrets are**

| Secret | Location |
|---|---|
| Jenkins and SonarQube passwords, token, Slack URL | `cicd/.env`, plain text, git-ignored |
| Database password | Terraform state, the generated inventory (both git-ignored), and `/opt/taskboard/.env` on each server |
| Jenkins encryption key | `/var/jenkins_home/secrets` in the `taskboard-cicd_jenkins-home` volume |

**Known limits, acceptable only in a local lab**

- The server containers are privileged, and Jenkins can control Docker. Both amount to full control of the WSL machine.
- The local site uses HTTP, and the local registry has no login.

---

## 16. The AWS version

The Terraform code in `terraform/envs/dev` and `terraform/envs/prod` creates the same design on AWS: a VPC across two zones, a load
balancer, an Auto Scaling group, RDS, and ECR. It passes validation, the security scan and the fake-AWS tests, but **it has never
been run on a real account**, so expect to fix a few things the first time.

| | Local | AWS |
|---|---|---|
| Cost | Free | Billed while it exists |
| Ansible connection | Docker | Systems Manager, no open SSH port |
| Database password | Generated by Terraform | Generated by Secrets Manager, never in Terraform state |
| State | Local file | S3 with locking |
| Database connection | Plain, inside the lab network | TLS with a verified certificate |

The commands and cost notes are in the [README](../README.md#aws-version-optional-costs-money). Set a billing alarm first, use
`dev`, and destroy it the same day.

---

## 17. Clean up

| Command | Deletes | Keeps |
|---|---|---|
| `./dev cicd-down` | Jenkins and SonarQube containers | Their data |
| `./dev cicd-down -v` | Those containers **and their data** | `cicd/.env` |
| `./dev down` | Servers, load balancer, registry and database, **including all tasks and stored images** | The code and Jenkins |

Rebuild from nothing with:

```bash
./dev up && ./dev deploy && ./dev cicd-up
```

`./dev down` followed by a full rebuild has not been tested end to end yet.
