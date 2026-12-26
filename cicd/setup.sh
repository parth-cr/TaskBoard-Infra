#!/usr/bin/env bash
# Starts SonarQube, replaces its default password, creates a scan token, then starts Jenkins.
# Safe to run again: it keeps the passwords in cicd/.env and replaces a token that no longer works.
set -euo pipefail
cd "$(dirname "$0")"
DOCKER_GID=$1
SONAR=http://localhost:9000

secret() { echo "Aa1!$(head -c 256 /dev/urandom | tr -dc 'A-Za-z0-9' | head -c 24)"; }

touch .env && chmod 600 .env
SONAR_TOKEN= SONAR_ADMIN_PASSWORD= JENKINS_ADMIN_PASSWORD= SLACK_WEBHOOK_URL= SONAR_DB_PASSWORD=
# shellcheck disable=SC1091
. ./.env
JENKINS_ADMIN_PASSWORD=${JENKINS_ADMIN_PASSWORD:-$(secret)}
SONAR_DB_PASSWORD=${SONAR_DB_PASSWORD:-$(secret)}
save() {
  printf "%s='%s'\n" JENKINS_ADMIN_PASSWORD "$JENKINS_ADMIN_PASSWORD" SONAR_ADMIN_PASSWORD "$SONAR_ADMIN_PASSWORD" \
    SONAR_DB_PASSWORD "$SONAR_DB_PASSWORD" \
    SONAR_TOKEN "$SONAR_TOKEN" DOCKER_GID "$DOCKER_GID" SLACK_WEBHOOK_URL "$SLACK_WEBHOOK_URL" > .env
}
# Compose refuses to start with an empty token, but the real one only exists once SonarQube is up
export JENKINS_ADMIN_PASSWORD DOCKER_GID SLACK_WEBHOOK_URL SONAR_DB_PASSWORD SONAR_TOKEN=${SONAR_TOKEN:-pending}
save
valid() { curl -fs -u "$1" "$SONAR/api/authentication/validate" | grep -q '"valid":true'; }

echo ">>> Starting SonarQube (the first start takes a minute or two)"
docker compose up -d sonarqube
for _ in $(seq 90); do
  curl -fsS "$SONAR/api/system/status" 2>/dev/null | grep -q '"status":"UP"' && break
  sleep 2
done
curl -fsS "$SONAR/api/system/status" | grep -q '"status":"UP"' || { echo "SonarQube did not start: docker logs taskboard-sonarqube" >&2; exit 1; }

if valid admin:admin; then
  echo ">>> New SonarQube: replacing the default password"
  SONAR_ADMIN_PASSWORD=${SONAR_ADMIN_PASSWORD:-$(secret)}
  save
  curl -fsS -u admin:admin -X POST "$SONAR/api/users/change_password" \
    --data-urlencode login=admin --data-urlencode previousPassword=admin --data-urlencode "password=$SONAR_ADMIN_PASSWORD" ||
    { echo "SonarQube refused SONAR_ADMIN_PASSWORD from cicd/.env. It needs 12+ characters with upper and lower case, a number and a symbol." >&2; exit 1; }
fi
valid "admin:$SONAR_ADMIN_PASSWORD" || { echo "SONAR_ADMIN_PASSWORD in cicd/.env is not SonarQube's current admin password." >&2; exit 1; }
if ! valid "$SONAR_TOKEN:"; then
  echo ">>> Creating a SonarQube token"
  SONAR_TOKEN=$(curl -fsS -u "admin:$SONAR_ADMIN_PASSWORD" -X POST "$SONAR/api/user_tokens/generate" \
    --data-urlencode "name=jenkins-$(date +%s)" --data-urlencode type=GLOBAL_ANALYSIS_TOKEN \
    | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
  [ -n "$SONAR_TOKEN" ] || { echo "Could not create a SonarQube token" >&2; exit 1; }
fi
save
export SONAR_TOKEN

echo ">>> Starting Jenkins"
docker compose up -d --build jenkins
for _ in $(seq 60); do
  curl -fsS -o /dev/null http://localhost:8081/login 2>/dev/null && break
  sleep 2
done
curl -fsS -o /dev/null http://localhost:8081/login || { echo "Jenkins did not start: docker logs taskboard-jenkins" >&2; exit 1; }
cat <<M

Jenkins:   http://localhost:8081   user: admin
SonarQube: http://localhost:9000   user: admin
Passwords: cicd/.env (JENKINS_ADMIN_PASSWORD, SONAR_ADMIN_PASSWORD)
Next: open the "taskboard" job in Jenkins and click Build with Parameters. After the first successful run,
Jenkins checks GitHub every 5 minutes and builds new commits by itself.
M
